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
    @State private var copiedReport = false
    @State private var showDevModeHelp = false
    @State private var tapTestRunning = false
    @State private var tapTestHit = false
    @State private var tapTestFailed = false
    @State private var tapTargetNormalized = CGPoint(x: 0.5, y: 0.5)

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
                        if let fault = c.lastFault, !c.isReady { faultCard(fault) }
                        if c.cellularStep != .none { cellularGuideCard }
                        if c.preparingDDI { ddiProgressCard }
                        if connectState == .done { doneBanner }
                        if c.isReady { tapTestCard }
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
        case .done: c.usingSharedVPN ? t("tunnel.shared_vpn") : t("tunnel.connected")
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
                    primaryButton(t("setup.open_settings"), systemImage: "gearshape.fill") {
                        c.preparePairingForSettings()
                        openDeveloperMode()
                    }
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
        if c.needsDDIPreparation && !c.preparingDDI {
            Text(t("ddi.offer_body"))
                .font(.caption)
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
            primaryButton(t("ddi.prepare_btn"), systemImage: "arrow.down.circle.fill") {
                Task { _ = await c.prepareDeveloperImage() }
            }
        } else if paired && !c.pairing && !c.preparingDDI && (connectState == .waiting || connectState == .failed) {
            primaryButton(connectState == .failed ? t("pair.try_again") : t("pair.connect"), systemImage: "bolt.fill") {
                Task { _ = await c.connect() }
            }
            .disabled(!c.tunnelConnected)
            .opacity(c.tunnelConnected ? 1 : 0.5)
        }
    }

    private var cellularGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView().tint(.cyan)
                Text(t("cellular.guide_title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button(t("common.cancel"), role: .destructive) {
                    c.cancelGuidedCellular()
                }
                .font(.caption.weight(.semibold))
            }
            Text(c.statusMessage)
                .font(.caption)
                .foregroundStyle(.cyan)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.cyan.opacity(0.5), lineWidth: 1))
    }

    private var ddiProgressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ProgressView().tint(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("ddi.preparing_title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(c.ddiStage == .download && c.ddiDownloadPercent > 0
                         ? String(format: t("ddi.downloading_pct"), c.ddiDownloadPercent)
                         : t(c.ddiStage.localizationKey))
                        .font(.caption)
                        .foregroundStyle(.cyan)
                }
                Spacer()
            }
            if c.ddiStage == .download && c.ddiDownloadPercent > 0 {
                ProgressView(value: Double(c.ddiDownloadPercent), total: 100)
                    .tint(.cyan)
            }
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.cyan.opacity(0.45), lineWidth: 1))
    }

    private func faultCard(_ fault: DiagnosticFault) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(fault.label)
                    .font(.caption.weight(.bold).monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(red.opacity(0.18), in: Capsule())
                    .foregroundStyle(red)
                Text(t(fault.titleKey))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
            }
            Text(t(fault.messageKey))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Text(t(fault.stepsKey))
                .font(.caption)
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if fault.fix == .openSettings {
                    primaryButton(t("setup.open_settings"), systemImage: "gearshape.fill") { openDeveloperMode() }
                } else if fault.fix == .prepareDDI && !c.preparingDDI {
                    primaryButton(t("ddi.prepare_btn"), systemImage: "arrow.down.circle.fill") {
                        Task { _ = await c.prepareDeveloperImage() }
                    }
                } else if fault == .cellularOnly && c.cellularStep == .none {
                    primaryButton(t("cellular.start_btn"), systemImage: "airplane") {
                        c.startGuidedCellular()
                    }
                }
                secondaryButton(copiedReport ? t("fault.report_copied") : t("fault.copy_report"),
                                systemImage: copiedReport ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.setItems(
                        [["public.utf8-plain-text": c.buildDiagnosticReport()]],
                        options: [.localOnly: true]
                    )
                    copiedReport = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(red.opacity(0.45), lineWidth: 1))
    }

    /// Interactive local touch verification: sends a real HID tap to our own button
    /// and confirms BOTH transport acceptance and an actual SwiftUI touch event.
    private var tapTestCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(t("taptest.title"), systemImage: tapTestHit ? "checkmark.circle.fill" : "hand.tap.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tapTestHit ? green : .white)
                Spacer()
                if let port = c.discoveredPort {
                    Text(":\(port)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(muted)
                }
            }
            Text(tapTestHit ? t("taptest.passed") : (tapTestFailed ? t("taptest.failed") : t("taptest.desc")))
                .font(.caption)
                .foregroundStyle(tapTestHit ? green : (tapTestFailed ? red : muted))
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if tapTestRunning {
                    tapTestHit = true
                    tapTestRunning = false
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } label: {
                HStack(spacing: 8) {
                    if tapTestRunning { ProgressView().tint(.white).controlSize(.small) }
                    Text(tapTestHit ? t("taptest.target_hit") : t("taptest.target_label"))
                        .font(.caption.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(tapTestHit ? green.opacity(0.25) : blue.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(tapTestHit ? green : blue, lineWidth: 1.5))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { updateTapTarget(geo.frame(in: .global)) }
                    .onChange(of: geo.frame(in: .global)) { _, frame in updateTapTarget(frame) }
            })

            primaryButton(t("taptest.run_btn"), systemImage: "hand.tap") {
                runSelfTestTap()
            }
            .disabled(tapTestRunning)
            .opacity(tapTestRunning ? 0.6 : 1)
        }
        .padding(14)
        .background(bgCard, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(tapTestHit ? green.opacity(0.5) : stroke, lineWidth: 1))
    }

    private func updateTapTarget(_ frame: CGRect) {
        let bounds = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds ?? CGRect(x: 0, y: 0, width: 393, height: 852)
        guard bounds.width > 0, bounds.height > 0 else { return }
        tapTargetNormalized = CGPoint(
            x: max(0.08, min(0.92, frame.midX / bounds.width)),
            y: max(0.10, min(0.90, frame.midY / bounds.height))
        )
    }

    private func runSelfTestTap() {
        tapTestHit = false
        tapTestFailed = false
        tapTestRunning = true
        let pt = tapTargetNormalized
        Task {
            let sent = await c.performSelfTestTap(normalizedX: pt.x, normalizedY: pt.y)
            try? await Task.sleep(for: .milliseconds(900))
            if tapTestRunning {
                tapTestRunning = false
                if !tapTestHit {
                    tapTestFailed = true
                    _ = sent
                }
            }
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
