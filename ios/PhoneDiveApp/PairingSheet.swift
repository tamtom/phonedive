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
    @State private var showDevModeHelp = false

    private var c: PhoneController { agent.controller }

    private func t(_ key: String) -> String { agent.loc(key) }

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
                        stepCard(1, t("pair.step1"), tunnelSubtitle, tunnelState) { tunnelBody }
                        stepCard(2, t("pair.step2"), pairSubtitle, pairState) { pairBody }
                        stepCard(3, t("pair.step3"), connectSubtitle, connectState) { connectBody }
                        if connectState == .done { doneBanner }
                        if !paired { devModeHelpTip }
                    }
                    .padding(18)
                    .animation(.snappy, value: c.pairingCode)
                    .animation(.snappy, value: c.pairing)
                    .animation(.snappy, value: c.hasSession)
                }
            }
            .navigationTitle(t("pair.nav_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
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
        c.refreshTunnelStatus()
        // The first time, iOS shows a VPN question. Wait for the user to read the explanation first.
        let firstTime = c.tunnelProfileMissing
        if !c.tunnelConnected && !c.tunnelBusy && !firstTime { await c.ensureTunnelUp() }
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
            Text(t("pair.header_title"))
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(t("pair.header_sub"))
                .font(.caption)
                .foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    // MARK: - Step 1: Tunnel

    private var tunnelSubtitle: String {
        switch tunnelState {
        case .done: t("tunnel.connected")
        case .working: t("status.starting")
        default: t("pair.needed_once")
        }
    }

    @ViewBuilder private var tunnelBody: some View {
        if tunnelState == .waiting {
            Text(t("pair.tunnel_body"))
                .font(.caption)
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
            primaryButton(t("pair.continue"), systemImage: "arrow.right") {
                Task {
                    await c.ensureTunnelUp()
                    await autoAdvance()
                }
            }
        }
    }

    // MARK: - Step 2: Pairing

    private var pairSubtitle: String {
        if let error = c.pairingError, !c.pairing { return error }
        if paired && !c.pairing { return String(format: t("pair.paired_with"), c.devices.first?.name ?? t("pair.this_iphone")) }
        if c.pairing { return c.pairingCode == nil ? t("ctrl.preparing_code") : t("pair.enter_in_settings") }
        return t("pair.takes_30")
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
                    secondaryButton(copied ? t("pair.copied_auto") : t("pair.copy_code"), systemImage: copied ? "checkmark" : "doc.on.doc") {
                        copy(code)
                    }
                    primaryButton(t("setup.open_settings"), systemImage: "gearshape.fill") { openDeveloperMode() }
                }

                VStack(alignment: .leading, spacing: 8) {
                    instruction(1, t("pair.instr1"))
                    instruction(2, t("pair.instr2"))
                    instruction(3, t("pair.instr3"))
                    instruction(4, t("pair.instr4"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Label(t("pair.stays_awake"), systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(muted)

                Button(t("common.cancel"), role: .destructive) { c.cancelPairing() }
                    .font(.caption.weight(.semibold))
            }
        } else if c.pairing {
            HStack(spacing: 10) {
                ProgressView()
                Text(t("ctrl.preparing_code")).font(.subheadline).foregroundStyle(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !paired || c.pairingError != nil {
            primaryButton(c.pairingError == nil ? t("pair.get_code") : t("pair.get_new_code"), systemImage: "key.fill") {
                copied = false
                c.startPairing()
            }
            .disabled(!c.tunnelConnected)
            .opacity(c.tunnelConnected ? 1 : 0.5)
        } else {
            HStack {
                Spacer()
                Button(t("pair.pair_again")) {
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
        case .done: c.isReady ? t("pair.connect_live") : t("pair.connect_starting_screen")
        case .working: t("tunnel.connecting")
        case .failed: c.lastError ?? t("pair.connect_failed")
        case .waiting: paired ? t("pair.ready_to_connect") : t("pair.after_pairing")
        }
    }

    @ViewBuilder private var connectBody: some View {
        if paired && !c.pairing && (connectState == .waiting || connectState == .failed) {
            primaryButton(connectState == .failed ? t("pair.try_again") : t("pair.connect"), systemImage: "bolt.fill") {
                Task { _ = await c.connect() }
            }
            .disabled(!c.tunnelConnected)
            .opacity(c.tunnelConnected ? 1 : 0.5)
        }
    }

    private var doneBanner: some View {
        Label(t("pair.done_banner"), systemImage: "checkmark.seal.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(green)
            .frame(maxWidth: .infinity)
            .padding(14)
            .background(green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .transition(.scale.combined(with: .opacity))
    }

    private var devModeHelpTip: some View {
        DisclosureGroup(isExpanded: $showDevModeHelp) {
            Text(t("pair.devmode_help"))
                .font(.caption)
                .foregroundStyle(muted)
                .padding(.top, 6)
        } label: {
            Label(t("pair.devmode_question"), systemImage: "questionmark.circle")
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
