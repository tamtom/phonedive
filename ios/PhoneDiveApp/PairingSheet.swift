import AVFoundation
import SwiftUI
import UIKit

/// Guided iPhone control setup: tunnel, one-time pairing, and connection, in order.
/// Each step shows its state, and a spinner while it works. The next step starts by itself.
struct PairingSheet: View {
    @Bindable var agent: PhoneDiveAgent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var copied = false
    @State private var showHelp = false
    @State private var showDevModeHelp = false
    @State private var micGranted = AVAudioApplication.shared.recordPermission == .granted

    private var c: PhoneController { agent.controller }

    private let bgPage = Color(red: 0.035, green: 0.047, blue: 0.071)
    private let bgCard = Color(red: 0.067, green: 0.086, blue: 0.133)
    private let stroke = Color(red: 0.122, green: 0.161, blue: 0.216)
    private let muted = Color(red: 0.580, green: 0.639, blue: 0.722)
    private let blue = Color(red: 0.231, green: 0.510, blue: 0.965)
    private let green = Color(red: 0.063, green: 0.725, blue: 0.506)
    private let red = Color(red: 0.937, green: 0.267, blue: 0.267)

    private enum StepState { case waiting, working, done, failed }

    private var tunnelState: StepState {
        if c.tunnelConnected { return .done }
        if c.tunnelBusy || c.tunnelStatus == .connecting || c.tunnelStatus == .reasserting { return .working }
        return .waiting
    }
    private var paired: Bool { !c.devices.isEmpty }
    private var pairState: StepState {
        if c.pairingError != nil && !c.pairing { return .failed }
        if paired && !c.pairing { return .done }
        if c.pairing { return .working }
        return .waiting
    }
    private var connectState: StepState {
        if c.isReady || c.hasSession { return .done }
        if c.connecting { return .working }
        if c.lastError != nil && paired && !c.pairing { return .failed }
        return .waiting
    }

    var body: some View {
        NavigationStack {
            ZStack {
                bgPage.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        header
                        stepCard(1, "Local tunnel", tunnelSubtitle, tunnelState) { tunnelBody }
                        stepCard(2, "Pair this iPhone", pairSubtitle, pairState) { pairBody }
                        stepCard(3, "Connect", connectSubtitle, connectState) { connectBody }
                        if !micGranted {
                            stepCard(4, "Microphone access", "Needed so PhoneDive can hear you", .waiting) {
                                primaryButton("Allow Microphone", systemImage: "mic.fill") {
                                    Task {
                                        let ok = await AVAudioApplication.requestRecordPermission()
                                        micGranted = ok
                                    }
                                }
                            }
                        }
                        if connectState == .done { doneBanner }
                        devModeHelpTip
                        actionButtonTip
                    }
                    .padding(18)
                    .animation(.snappy, value: c.pairingCode)
                    .animation(.snappy, value: c.pairing)
                    .animation(.snappy, value: c.hasSession)
                }
            }
            .navigationTitle("iPhone Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .preferredColorScheme(.dark)
        }
        .task { await autoAdvance() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await autoAdvance() } }
        }
        .onChange(of: c.pairingCode) { _, code in
            if let code, !code.isEmpty {
                copy(code)
            }
        }
        .onChange(of: c.isReady) { _, ready in
            if ready {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    dismiss()
                }
            }
        }
    }

    /// Runs the next step that needs no input from the user.
    private func autoAdvance() async {
        micGranted = AVAudioApplication.shared.recordPermission == .granted
        c.refreshTunnelStatus()
        if !c.tunnelConnected && !c.tunnelBusy { await c.ensureTunnelUp() }
        if !paired && c.tunnelConnected && !c.pairing && c.pairingError == nil {
            copied = false
            c.startPairing()
        } else if paired && !c.hasSession && !c.connecting && !c.pairing {
            _ = await c.connect()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.cyan, blue], startPoint: .top, endPoint: .bottom))
            Text("Let PhoneDive see and tap your screen")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Everything stays on this iPhone. You pair only once.")
                .font(.caption)
                .foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    // MARK: - Step 1: Tunnel

    private var tunnelSubtitle: String {
        switch tunnelState {
        case .done: "Connected"
        case .working: "Starting…"
        default: c.tunnelStatus == .invalid ? "Allow the VPN once when iOS asks" : "Off"
        }
    }

    @ViewBuilder private var tunnelBody: some View {
        if tunnelState == .waiting {
            primaryButton("Start tunnel", systemImage: "network") {
                Task { await c.ensureTunnelUp() }
            }
        }
    }

    // MARK: - Step 2: Pairing

    private var pairSubtitle: String {
        if let error = c.pairingError, !c.pairing { return error }
        if paired && !c.pairing { return "Paired with \(c.devices.first?.name ?? "this iPhone")" }
        if c.pairing { return c.pairingCode == nil ? "Preparing your code…" : "Enter this code in Settings" }
        return "Takes about 30 seconds"
    }

    @ViewBuilder private var pairBody: some View {
        if let code = c.pairingCode, c.pairing {
            VStack(spacing: 12) {
                Text(code)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .tracking(8)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    .contentTransition(.numericText())
                    .onTapGesture { copy(code) }

                HStack(spacing: 10) {
                    secondaryButton(copied ? "Copied automatically" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        copy(code)
                    }
                    primaryButton("Open Settings", systemImage: "gearshape.fill") { openDeveloperMode() }
                }

                VStack(alignment: .leading, spacing: 8) {
                    instruction(1, "Go to Privacy & Security → Developer Mode.")
                    instruction(2, "Tap “Pair with PhoneDive”.")
                    instruction(3, "Enter your iPhone passcode, then this code.")
                    instruction(4, "Come back here. PhoneDive connects by itself.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Label("PhoneDive stays awake while you do this. Take your time.", systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(muted)

                Button("Cancel", role: .destructive) { c.cancelPairing() }
                    .font(.caption.weight(.semibold))
            }
        } else if c.pairing {
            HStack(spacing: 10) {
                ProgressView()
                Text("Preparing your code…").font(.subheadline).foregroundStyle(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !paired || c.pairingError != nil {
            primaryButton(c.pairingError == nil ? "Get pairing code" : "Get a new code", systemImage: "key.fill") {
                copied = false
                c.startPairing()
            }
            .disabled(!c.tunnelConnected)
            .opacity(c.tunnelConnected ? 1 : 0.5)
        } else {
            HStack {
                Spacer()
                Button("Pair again") {
                    copied = false
                    c.startPairing()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(muted)
                .disabled(c.hasSession)
            }
        }
    }

    // MARK: - Step 3: Connect

    private var connectSubtitle: String {
        switch connectState {
        case .done: c.isReady ? "Live: PhoneDive can see and tap" : "Connected, starting the screen…"
        case .working: "Connecting…"
        case .failed: c.lastError ?? "Connection failed"
        case .waiting: paired ? "Ready to connect" : "After pairing"
        }
    }

    @ViewBuilder private var connectBody: some View {
        if paired && !c.pairing && (connectState == .waiting || connectState == .failed) {
            primaryButton(connectState == .failed ? "Try again" : "Connect", systemImage: "bolt.fill") {
                Task { _ = await c.connect() }
            }
            .disabled(!c.tunnelConnected)
            .opacity(c.tunnelConnected ? 1 : 0.5)
        }
    }

    private var doneBanner: some View {
        Label("All set. Say “Open the App Store”.", systemImage: "checkmark.seal.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(green)
            .frame(maxWidth: .infinity)
            .padding(14)
            .background(green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .transition(.scale.combined(with: .opacity))
    }

    private var devModeHelpTip: some View {
        DisclosureGroup(isExpanded: $showDevModeHelp) {
            Text("If Settings → Privacy & Security doesn't show Developer Mode yet, plug your iPhone into a Mac with Xcode once so iOS reveals the Developer Mode switch and mounts the Developer Disk Image. After that one-time step, PhoneDive runs standalone without any cable.")
                .font(.caption)
                .foregroundStyle(muted)
                .padding(.top, 6)
        } label: {
            Label("Don't see Developer Mode in Settings?", systemImage: "questionmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(muted)
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
    }

    private var actionButtonTip: some View {
        DisclosureGroup(isExpanded: $showHelp) {
            Text("Add PhoneDive to Control Center (+ → PhoneDive), or set Settings → Action Button → Shortcut → “Start PhoneDive” for 1-tap voice control from any screen.")
                .font(.caption)
                .foregroundStyle(muted)
                .padding(.top, 6)
        } label: {
            Label("Launch in 1 tap (Control Center & Action Button)", systemImage: "button.horizontal.top.press")
                .font(.caption.weight(.semibold))
                .foregroundStyle(muted)
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Pieces

    private func stepCard<Content: View>(_ n: Int, _ title: String, _ subtitle: String, _ state: StepState,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                stepBadge(n, state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(state == .failed ? red : (state == .done ? green : muted))
                        .contentTransition(.opacity)
                }
                Spacer()
            }
            content()
        }
        .padding(16)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(state == .working ? blue.opacity(0.6) : stroke, lineWidth: 1))
    }

    @ViewBuilder private func stepBadge(_ n: Int, _ state: StepState) -> some View {
        ZStack {
            Circle().fill(badgeColor(state).opacity(state == .waiting ? 0.18 : 1)).frame(width: 30, height: 30)
            switch state {
            case .working: ProgressView().tint(.white).controlSize(.small)
            case .done: Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            case .failed: Image(systemName: "exclamationmark").font(.caption.weight(.bold)).foregroundStyle(.white)
            case .waiting: Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(muted)
            }
        }
        .animation(.snappy, value: state)
    }

    private func badgeColor(_ state: StepState) -> Color {
        switch state {
        case .done: green
        case .failed: red
        case .working: blue
        case .waiting: muted
        }
    }

    private func instruction(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.caption2.weight(.bold)).foregroundStyle(blue).frame(width: 14)
            Text(text).font(.caption).foregroundStyle(.white.opacity(0.85))
        }
    }

    private func primaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(blue, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func secondaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func copy(_ code: String) {
        UIPasteboard.general.string = code
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation { copied = true }
    }

    /// Opens Settings. iOS has no public link to Developer Mode, so try the private paths first.
    private func openDeveloperMode() {
        let candidates = [
            "App-prefs:root=Privacy&path=DEVELOPER_MODE",
            "App-prefs:Privacy&path=DEVELOPER_MODE",
            "App-prefs:root=Privacy",
            "App-prefs:",
        ]
        Task { @MainActor in
            for raw in candidates {
                guard let url = URL(string: raw) else { continue }
                if await UIApplication.shared.open(url) { return }
            }
        }
    }
}
