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
    @State private var tapAttempt = UUID()
    @State private var receivedAt: ContinuousClock.Instant?
    @State private var targetRect = CGRect.zero
    @State private var unconfirmed = false
    @State private var tapTestHit = false
    @State private var tapTestFailed = false
    @State private var tapTargetNormalized = CGPoint(x: 0.5, y: 0.5)
    @State private var showSpeedCheck = false
    @State private var retryCount = 0
    @State private var retryTask: Task<Void, Never>?

    private var c: PhoneController { agent.controller }

    private func t(_ key: String) -> String { agent.loc(key) }

    private let ink = DivePalette.ink
    private let bgCard = DivePalette.cardFill
    private let stroke = DivePalette.hairline
    private let muted = DivePalette.detail
    private let blue = DivePalette.skyBlue
    private let green = DivePalette.sea
    private let red = DivePalette.coralDeep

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
        if c.isReady { return .done }
        if c.connecting || c.hasSession { return .working }
        if c.lastError != nil && paired && !c.pairing { return .failed }
        return .waiting
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DiveSky(calm: true)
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
                        if c.isReady {
                            tapTestCard
                            secondaryButton(t("speedcheck.open"), systemImage: "gauge.with.dots.needle.67percent") {
                                showSpeedCheck = true
                            }
                        }
                        if retryTask != nil {
                            HStack {
                                ProgressView().controlSize(.small).tint(blue)
                                Text(t("pair.retrying")).font(.caption).foregroundStyle(muted)
                                Spacer()
                                Button(t("common.cancel")) {
                                    retryTask?.cancel()
                                    retryTask = nil
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(red)
                            }
                            .padding(14)
                            .diveCard(radius: 18)
                        }
                        if !paired { devModeHelpTip }
                    }
                    .padding(18)
                    .animation(.snappy, value: c.pairingCode)
                    .animation(.snappy, value: c.pairing)
                    .animation(.snappy, value: c.hasSession)
                }
            }
            .foregroundStyle(ink)
            .navigationTitle(t("pair.nav_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                }
            }
            .preferredColorScheme(.light)
            .tint(blue)
            .sheet(isPresented: $showSpeedCheck) {
                SpeedCheckSheet(agent: agent)
            }
        }
        .task { await autoAdvance() }
        .onDisappear {
            tapAttempt = UUID(); tapTestRunning = false
            retryTask?.cancel(); retryTask = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await autoAdvance() } }
            else {
                tapAttempt = UUID(); tapTestRunning = false
                retryTask?.cancel(); retryTask = nil
            }
        }
        .onChange(of: c.pairingCode) { _, code in
            if let code, !code.isEmpty {
                copy(code)
            }
        }
        .onChange(of: c.isReady) { _, ready in
            if ready {
                agent.checkedDevice = c.reachableDevice?.id.rawValue
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    /// Runs the next step that needs no input from the user.
    /// Automatically retries only transient connection faults (up to 2 times) with a visible Cancel button;
    /// never silently retries denied permissions, unconfirmed taps, or account refusals.
    private func autoAdvance() async {
        c.refreshTunnelStatus()
        // The first time, iOS shows a VPN question. Wait for the user to read the explanation first.
        let firstTime = c.tunnelProfileMissing
        if !c.tunnelConnected && !c.tunnelBusy && !firstTime { await c.ensureTunnelUp() }
        if !paired && c.tunnelConnected && !c.pairing && c.pairingError == nil {
            copied = false
            c.startPairing()
        } else if paired && !c.hasSession && !c.connecting && !c.pairing {
            let ok = await c.connect()
            if ok {
                retryCount = 0
                retryTask?.cancel(); retryTask = nil
            } else if let fault = c.lastFault, fault.isTransient, retryCount < 2, scenePhase == .active {
                retryCount += 1
                retryTask?.cancel()
                retryTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, scenePhase == .active, !c.isReady else { retryTask = nil; return }
                    retryTask = nil
                    _ = await c.connect()
                }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 10) {
            DiveCloud(
                symbol: c.isReady ? "checkmark" : (c.lastFault != nil ? "exclamationmark" : nil),
                moving: c.connecting || c.pairing || c.tunnelBusy,
                alert: c.lastFault != nil && !c.isReady,
                paused: showSpeedCheck || scenePhase != .active
            )
            .frame(width: 96, height: 96)
            Text(t("pair.header_title"))
                .font(.title3.weight(.bold))
                .foregroundStyle(ink)
                .multilineTextAlignment(.center)
            Text(t("pair.header_sub"))
                .font(.subheadline)
                .foregroundStyle(muted)
                .multilineTextAlignment(.center)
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
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(DivePalette.fieldFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(stroke, lineWidth: 1))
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
                ProgressView().tint(blue)
                Text(t("cellular.guide_title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                Spacer()
                Button(t("common.cancel"), role: .destructive) {
                    c.cancelGuidedCellular()
                }
                .font(.caption.weight(.semibold))
            }
            Text(c.statusMessage)
                .font(.caption)
                .foregroundStyle(DivePalette.skyDeep)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .diveCard(radius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(blue.opacity(0.35), lineWidth: 1.2))
    }

    private var ddiProgressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ProgressView().tint(blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("ddi.preparing_title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ink)
                    Text(c.ddiStage == .download && c.ddiDownloadPercent > 0
                         ? String(format: t("ddi.downloading_pct"), c.ddiDownloadPercent)
                         : t(c.ddiStage.localizationKey))
                        .font(.caption)
                        .foregroundStyle(DivePalette.skyDeep)
                }
                Spacer()
            }
            if c.ddiStage == .download && c.ddiDownloadPercent > 0 {
                ProgressView(value: Double(c.ddiDownloadPercent), total: 100)
                    .tint(blue)
            }
        }
        .padding(16)
        .diveCard(radius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(blue.opacity(0.35), lineWidth: 1.2))
    }

    private func faultCard(_ fault: DiagnosticFault) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(fault.label)
                    .font(.caption.weight(.bold).monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(red.opacity(0.14), in: Capsule())
                    .foregroundStyle(red)
                Text(t(fault.titleKey))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink)
                Spacer()
            }
            Text(t(fault.messageKey))
                .font(.caption)
                .foregroundStyle(ink.opacity(0.88))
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
                DisclosureGroup(t("help.preview")) {
                    Text(c.buildDiagnosticReport()).font(.caption.monospaced()).textSelection(.enabled)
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
        .padding(16)
        .diveCard(radius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(red.opacity(0.40), lineWidth: 1.2))
    }

    /// Interactive local touch verification: sends a real HID tap to our own button
    /// and confirms BOTH transport acceptance and an actual SwiftUI touch event.
    private var tapTestCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(t("taptest.title"), systemImage: tapTestHit ? "checkmark.circle.fill" : "hand.tap.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tapTestHit ? green : ink)
                Spacer()
                if let port = c.discoveredPort {
                    Text(":\(port)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(muted)
                }
            }
            Text(tapTestHit ? t("taptest.passed") : (tapTestFailed ? t(unconfirmed ? "taptest.unconfirmed" : "taptest.failed") : t("taptest.desc")))
                .font(.caption)
                .foregroundStyle(tapTestHit ? green : (tapTestFailed ? red : muted))
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if tapTestRunning {
                    receivedAt = .now
                }
            } label: {
                HStack(spacing: 8) {
                    if tapTestRunning { ProgressView().tint(tapTestHit ? green : blue).controlSize(.small) }
                    Text(tapTestHit ? t("taptest.target_hit") : t("taptest.target_label"))
                        .font(.caption.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(tapTestHit ? green.opacity(0.14) : blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(tapTestHit ? green : blue, lineWidth: 1.5))
                .foregroundStyle(tapTestHit ? green : DivePalette.skyDeep)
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
        .padding(16)
        .diveCard(radius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(tapTestHit ? green.opacity(0.45) : Color.white, lineWidth: 1.2))
    }

    private func updateTapTarget(_ frame: CGRect) {
        targetRect = frame
        let bounds = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds ?? CGRect(x: 0, y: 0, width: 393, height: 852)
        guard bounds.width > 0, bounds.height > 0 else { return }
        tapTargetNormalized = CGPoint(x: frame.midX / bounds.width, y: frame.midY / bounds.height)
    }

    private func runSelfTestTap() {
        let rect = targetRect
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              scene.screen.bounds.contains(rect), !rect.isEmpty, c.isReady,
              (0.08...0.92).contains(tapTargetNormalized.y), (0.05...0.95).contains(tapTargetNormalized.x) else {
            tapTestHit = false
            unconfirmed = true
            tapTestFailed = true
            return
        }
        let id = UUID()
        tapAttempt = id
        tapTestHit = false
        tapTestFailed = false
        unconfirmed = false
        tapTestRunning = true
        receivedAt = nil
        let pt = tapTargetNormalized
        let began = ContinuousClock.now
        Task {
            let sent = await c.performSelfTestTap(normalizedX: pt.x, normalizedY: pt.y)
            let deadline = min(began.advanced(by: .seconds(6)), ContinuousClock.now.advanced(by: .milliseconds(900)))
            while tapAttempt == id && receivedAt == nil && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard tapAttempt == id else { return }
            tapTestRunning = false
            tapTestHit = sent && c.isReady && rect == targetRect && receivedAt.map { $0 >= began && $0 <= deadline } == true && ContinuousClock.now - began < .seconds(6)
            let duration = began.duration(to: receivedAt ?? .now).components
            let ms = duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
            agent.appendLog("PD_METRIC test_tap_ms=\(ms) ok=\(tapTestHit ? 1 : 0)")
            unconfirmed = !sent || rect != targetRect
            tapTestFailed = !tapTestHit
            UINotificationFeedbackGenerator().notificationOccurred(tapTestHit ? .success : .warning)
        }
    }

    private var doneBanner: some View {
        Label(t("pair.done_banner"), systemImage: "checkmark.seal.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(green)
            .frame(maxWidth: .infinity)
            .padding(14)
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(green.opacity(0.35), lineWidth: 1.2))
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
        .padding(16)
        .diveCard(radius: 22)
    }

    // MARK: - Pieces

    private func stepCard<Content: View>(_ n: Int, _ title: String, _ subtitle: String, _ state: StepState,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                stepBadge(n, state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(ink)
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
        .diveCard(radius: 22)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(state == .working ? blue.opacity(0.55) : Color.white, lineWidth: 1.2))
    }

    @ViewBuilder private func stepBadge(_ n: Int, _ state: StepState) -> some View {
        ZStack {
            Circle().fill(badgeColor(state).opacity(state == .waiting ? 0.14 : 1)).frame(width: 30, height: 30)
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
            Text(text).font(.caption).foregroundStyle(ink.opacity(0.88))
        }
    }

    private func primaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(DiveButtonStyle(.primary))
    }

    private func secondaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(DiveButtonStyle(.quiet))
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
