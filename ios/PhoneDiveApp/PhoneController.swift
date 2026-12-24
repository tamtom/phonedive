import CellUse
import CellUseTunnel
import DeviceHubClient
import DeviceHubCore
import DeviceHubDiagnostics
import DeviceHubLive
import DeviceHubMedia
import DeviceHubPersistence
import DeviceHubTransport
import Foundation
import NetworkExtension
import Observation
import PhoneProbeCore
import UIKit
import UserNotifications

struct ActionOutcome: Sendable {
    let ok: Bool
    let note: String
}

struct SettleResult: Sendable {
    let frame: RemoteDisplayFrame
    let sample: ViewportSample
    let reason: ScreenSettleTracker.SettleReason
    let settleMs: Int
    let firstDeltaMs: Int?
    let framesObserved: Int
    let didChange: Bool
}

enum DDIPreparationStage: UInt8, Equatable, Sendable {
    case connecting = 0, checking, download, verify, identifiers, signing, transfer, confirm, controls

    var localizationKey: String {
        switch self {
        case .connecting: "ddi.stage.connecting"
        case .checking: "ddi.stage.checking"
        case .download: "ddi.stage.download"
        case .verify: "ddi.stage.verify"
        case .identifiers: "ddi.stage.identifiers"
        case .signing: "ddi.stage.signing"
        case .transfer: "ddi.stage.transfer"
        case .confirm: "ddi.stage.confirm"
        case .controls: "ddi.stage.controls"
        }
    }
}

/// Pure scroll-trajectory generator with zero-overshoot vertical deceleration braking.
enum ScrollTrajectory {
    struct Waypoint: Equatable, Sendable {
        let x: Double
        let y: Double
        let delayMs: Int
    }

    static func build(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        durationMs: Int,
        holdEndMs: Int = 0
    ) -> [Waypoint] {
        let isVertical = abs(toY - fromY) > abs(toX - fromX)
        let steps = max(6, min(18, durationMs / 24))
        let stepDelay = max(12, durationMs / steps)
        var out: [Waypoint] = []

        if isVertical {
            // Mirror Mobile Dive's empirically verified WebKit zero-overshoot profile:
            // cubic deceleration to ~0.75% before target, 6 micro-steps @ 32ms, then 50ms rest before lift.
            let deltaY = toY - fromY
            let tailMagnitude = min(max(abs(deltaY) * 0.015, 6.0), 22.0)
            let tail = deltaY >= 0 ? tailMagnitude : -tailMagnitude
            let slowY = abs(deltaY) > tailMagnitude * 2 ? (toY - tail) : toY

            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let f = t + t * t - t * t * t
                out.append(Waypoint(
                    x: fromX + (toX - fromX) * f,
                    y: fromY + (slowY - fromY) * f,
                    delayMs: stepDelay
                ))
            }
            if slowY != toY {
                for j in 1...4 {
                    let frac = Double(j) / 4.0
                    out.append(Waypoint(
                        x: toX,
                        y: slowY + (toY - slowY) * frac,
                        delayMs: 16
                    ))
                }
            }
            out.append(Waypoint(x: toX, y: toY, delayMs: max(35, holdEndMs)))
        } else {
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let f = t * (2.0 - t)
                out.append(Waypoint(
                    x: fromX + (toX - fromX) * f,
                    y: fromY + (toY - fromY) * f,
                    delayMs: stepDelay
                ))
            }
            if holdEndMs > 0 {
                out.append(Waypoint(x: toX, y: toY, delayMs: holdEndMs))
            }
        }
        return out
    }
}

/// Owns the embedded loopback VPN tunnel (`CellUseTunnel`), one-time Developer Mode pairing,
/// `DeviceHubClient` session, live `RemoteDisplayFrame` stream, and HID + AppService execution.
@MainActor
@Observable
final class PhoneController {
    let tunnel = CellUseTunnelController(
        providerBundleIdentifier: (Bundle.main.bundleIdentifier ?? "app.phonedive") + ".tunnel"
    )
    let launcher = PairedLauncher()
    let uiTree = NativeUITreeClient()
    /// Always-on native iOS Accessibility UI Tree (`remoteAXService`) with automatic OCR gap-fill & fallback.
    var uiTreeEnabled = true

    private(set) var initialized = false
    private(set) var devices: [DeviceSummary] = []
    private(set) var pairing = false
    private(set) var advertising = false
    private(set) var pairingCode: String?
    private(set) var connecting = false
    private(set) var inputReady = false
    private(set) var statusMessage = L10n.t("ctrl.preparing")
    private(set) var latestFrame: RemoteDisplayFrame?
    private(set) var receivedFrames = 0
    private(set) var activeAppHint = "iPhone"
    /// Last non-PhoneDive bundle ID launched during a session, so confirming inside PhoneDive can bounce cleanly back.
    private(set) var lastTargetBundleID: String?
    private(set) var lastError: String?
    /// Structured diagnostic fault for actionable UI codes (`PD-10`...`PD-50`) and support reports.
    private(set) var lastFault: DiagnosticFault?
    /// Stored copy of the tunnel status, so SwiftUI updates when it changes.
    private(set) var tunnelStatus: NEVPNStatus = .invalid
    /// True when PhoneDive detected and reused the user's own VPN (e.g. Clash/sing-box/Surge/Shadowrocket)
    /// that already reflects `10.7.0.1` to this iPhone.
    private(set) var usingSharedVPN = false
    /// True when iOS has no VPN profile for PhoneDive. The next tunnel start then shows the system question.
    private(set) var tunnelProfileMissing = false
    private(set) var tunnelBusy = false
    /// A pairing error for the user, in plain words.
    private(set) var pairingError: String?
    private(set) var justPaired: DeviceSummary?
    private(set) var lastTransportMode: String = ""
    /// Last verified `_remotepairing._tcp` port used over loopback.
    private(set) var discoveredPort: UInt16?
    /// True when iOS reported a missing/unmounted Developer Disk Image so the UI offers 1-tap on-device preparation.
    /// Live guided-cellular startup step (matching Mobile Dive's Airplane Mode toggle workaround for 5G).
    enum CellularStep: Equatable {
        case none
        case turnOnAirplane
        case connectingOffline
        case turnOffAirplane
        case verifying
    }

    private(set) var needsDDIPreparation = false
    private(set) var preparingDDI = false
    private(set) var ddiStage: DDIPreparationStage = .connecting
    private(set) var ddiDownloadPercent: Int = 0
    private(set) var cellularStep: CellularStep = .none
    private(set) var lastNetworkKind: NetworkKind = .unknown

    @ObservationIgnored var onNewFrame: ((RemoteDisplayFrame) -> Void)?
    @ObservationIgnored private var frameWaiters: [UUID: (RemoteDisplayFrame) -> Void] = [:]
    @ObservationIgnored private var hidBusy = false
    @ObservationIgnored private var hidWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var client: DeviceHubClient?
    @ObservationIgnored private var nativeSessions: NativeSessionClient?
    @ObservationIgnored private var pairingPersistence: PairingPersistenceClient?
    @ObservationIgnored private var activeRoute: ConnectionRoute?
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private let availability = AvailabilityObserver<[DeviceSummary]>()
    @ObservationIgnored private let pairingBackground = PairingBackgroundTask()
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var ddiTask: Task<Void, Never>?
    @ObservationIgnored private var cellularTask: Task<Bool, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private var routeDiagnostics: RouteDiagnostics?
    @ObservationIgnored private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var lastDeviceIDKey = "phonedive.lastDeviceID"
    @ObservationIgnored private var vpnObserver: NSObjectProtocol?
    @ObservationIgnored private var timelineEvents: [String] = []
    @ObservationIgnored private var lastMutationAxMs: UInt64 = 0
    @ObservationIgnored private var lastAxVisualHash: UInt64 = 0
    @ObservationIgnored private var lastAxSnapshot: UITreeSnapshot?
    @ObservationIgnored private var lastAxSeqSeen: UInt64 = 0
    @ObservationIgnored private var lastLoggedAxMode = ""
    @ObservationIgnored private var cachedObservation: (revision: Int, includeImage: Bool, som: Bool, maxDim: CGFloat, quality: CGFloat, obs: ScreenObservation)?
    private(set) var screenRevision = 0
    private(set) var nativePNGPaused = false

    var tunnelConnected: Bool { usingSharedVPN || tunnelStatus == .connected }
    var tunnelText: String {
        if usingSharedVPN { return L10n.t("tunnel.shared_vpn") }
        switch tunnelStatus {
        case .connected: return L10n.t("tunnel.connected")
        case .connecting, .reasserting: return L10n.t("tunnel.connecting")
        case .disconnecting: return L10n.t("tunnel.stopping")
        case .disconnected: return L10n.t("tunnel.off")
        case .invalid: return L10n.t("tunnel.not_set_up")
        @unknown default: return L10n.t("tunnel.unknown")
        }
    }

    private func recordTimeline(_ event: String) {
        let sec = String(format: "%.1fs", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 10_000))
        timelineEvents.append("\(sec) \(event)")
        if timelineEvents.count > 40 {
            timelineEvents.removeFirst(timelineEvents.count - 40)
        }
    }

    /// Generates a privacy-safe diagnostic report (fixed words + device model + iOS version + timing).
    func buildDiagnosticReport() -> String {
        DiagnosticsReport.build(
            fault: lastFault,
            routeMode: usingSharedVPN ? "your VPN (shared 10.7.0.1)" : "PhoneDive Tunnel (\(tunnelText))",
            network: lastNetworkKind,
            port: discoveredPort,
            devMode: DeveloperModeProbe.enabled(),
            transport: lastTransportMode,
            steps: timelineEvents
        )
    }

    /// Signals `BGContinuedProcessingTask` right before switching out to iOS Settings during pairing.
    func preparePairingForSettings() {
        pairingBackground.prepareForSettings()
    }

    /// Finds the iOS prompt "PhoneDive wants to open …" and taps its "Open" button.
    func confirmOpenPromptIfShown() async -> Bool {
        guard hasSession else { return false }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(2500))
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            guard let obs = await observe(includeImage: false, annotateSoM: false) else { continue }
            // iOS prompts that only confirm what the user asked for: open another app, paste.
            let prompt = obs.elements.contains {
                let t = $0.label.lowercased()
                return t.contains("wants to open") || t.contains("would like to paste") || t.contains("يريد فتح")
            }
            guard prompt, let open = obs.elements.first(where: {
                let t = $0.label.trimmingCharacters(in: .whitespaces).lowercased()
                return ["open", "allow paste", "فتح", "السماح باللصق"].contains(t)
            }) else { continue }
            NSLog("PhoneDive: tapping \(open.label) on an iOS prompt")
            _ = await tapGrid(x: open.gridX, y: open.gridY)
            return true
        }
        return false
    }

    func refreshTunnelStatus() {
        tunnelStatus = tunnel.status
        if vpnObserver == nil {
            vpnObserver = NotificationCenter.default.addObserver(
                forName: .NEVPNStatusDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.tunnelStatus = self?.tunnel.status ?? .invalid }
            }
        }
    }

    var hasSession: Bool { session != nil }
    var isReady: Bool {
        ControlReadiness.isReady(
            hasSession: hasSession,
            inputReady: inputReady,
            sharingDisplay: sharingDisplay,
            nativePNGPaused: nativePNGPaused,
            frameAgeSeconds: latestFrame.map { Date().timeIntervalSince($0.metadata.receivedAt) }
        )
    }

    private(set) var sharingDisplay = false
    @ObservationIgnored private var sharingEnded: (() -> Void)?
    #if !targetEnvironment(simulator)
    @ObservationIgnored private var display: SharedDisplay?
    #endif

    func beginDisplaySharing(onEnd: @escaping () -> Void) async -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard isReady, let source = latestFrame, source.metadata.orientation == .portrait else { return false }
        let metadata = source.metadata
        let session = SharedDisplay(receive: { [weak self] image in
            guard let self, self.sharingDisplay else { return }
            guard let image else { self.latestFrame = nil; return }
            let info = ScreenshotMetadata(generation: metadata.generation, receivedAt: Date(),
                pixelSize: metadata.pixelSize, orientation: metadata.orientation)
            self.publishFrame(RemoteDisplayFrame(metadata: .screenshot(info), image: image))
        }, ended: onEnd)
        display = session
        sharingEnded = onEnd
        sharingDisplay = true
        latestFrame = nil
        lastAxSnapshot = nil
        cachedObservation = nil
        guard await session.begin(), isReady else { endDisplaySharing(); return false }
        // Disable native PNG polling completely while ScreenCaptureKit delivers display frames (Action #31).
        setNativePNGPaused(true)
        return true
        #endif
    }

    func endDisplaySharing() {
        setNativePNGPaused(false)
        guard sharingDisplay else { return }
        #if !targetEnvironment(simulator)
        display?.stop()
        display = nil
        #endif
        latestFrame = nil
        lastAxSnapshot = nil
        cachedObservation = nil
        sharingDisplay = false
        sharingEnded = nil
    }

    private func publishFrame(_ frame: RemoteDisplayFrame) {
        latestFrame = frame
        receivedFrames += 1
        screenRevision += 1
        cachedObservation = nil
        // Non-blocking background AX tree sync: absorb new AX trees as they arrive without delaying HID or frames (Action #21).
        if uiTreeEnabled && uiTree.isAvailable {
            let seq = uiTree.currentSeq
            if seq > lastAxSeqSeen, let snap = uiTree.latestSnapshot() {
                lastAxSeqSeen = seq
                lastAxSnapshot = snap
                if !snap.frontApp.isEmpty { activeAppHint = snap.frontApp }
            }
        }
        for waiter in frameWaiters.values { waiter(frame) }
        onNewFrame?(frame)
    }

    /// Immediately cancels any in-flight native Rust typing or gesture path (e.g. on user speech interruption).
    func cancelInFlightInput() {
        phonedive_cancel_fast_op(0)
    }
    var reachableDevice: DeviceSummary? {
        if let saved = UserDefaults.standard.string(forKey: lastDeviceIDKey),
           let match = devices.first(where: { $0.id.rawValue == saved && $0.reachability == .reachable }) {
            return match
        }
        return devices.first(where: { $0.reachability == .reachable }) ?? devices.first
    }

    func prepare(useEmbeddedTunnel: Bool = true, peerIP: String = "10.7.0.1", loadOnly: Bool = false) async {
        if useEmbeddedTunnel {
            // Without a saved profile, iOS shows the VPN question. The setup explains it first,
            // so do not start the tunnel at launch in that case.
            let saved = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
            tunnelProfileMissing = saved.isEmpty
            if !loadOnly && !tunnelProfileMissing { await ensureTunnelUp() }
        }
        guard !initialized else { return }
        do {
            let route = try ConnectionRoute(mode: .localVPN, peer: peerIP)
            let dir = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let diagnostics = try DeviceHubDiagnosticsRuntime.live(applicationSupportDirectory: dir)
            let routeRecorder = RouteDiagnostics(mode: route.mode)
            routeDiagnostics = routeRecorder
            // Keep probeScreenshots = true so iOS preserves microphone capture across apps!
            let native = RoutedNativeClient.wrap(
                try NativeSessionClient.deviceHubLive(probeScreenshots: true),
                route: route,
                diagnostics: routeRecorder
            )
            let config = try DeviceHubTransportConfiguration(
                controllerDisplayName: "PhoneDive",
                controllerModel: "Mac17,7",
                remoteTargetPolicy: .authenticatedDevices
            )
            let persistence = PairingPersistenceClient.live(
                descriptor: .pairingVault(service: "\(Bundle.main.bundleIdentifier ?? "app.phonedive").pairing")
            )
            self.nativeSessions = native
            self.pairingPersistence = persistence
            self.activeRoute = route
            client = DeviceHubClient.live(
                nativeSessions: native,
                configuration: config,
                diagnostics: diagnostics.recorder,
                pairingPersistence: persistence
            )
            devices = try await client!.pairedDevices()
            initialized = true
            statusMessage = devices.isEmpty
                ? L10n.t("ctrl.pair_in_settings")
                : L10n.t("ctrl.paired_ready")
            // Discovery makes iOS show the local network question. During the first setup,
            // wait for the pairing step, which explains the question.
            if !loadOnly && !devices.isEmpty && !tunnelProfileMissing { startDiscovery() }
        } catch {
            lastError = error.localizedDescription
            statusMessage = L10n.f("ctrl.setup_failed", error.localizedDescription)
        }
    }

    func installOpenPromptHandler() {
        Teleport.confirmOpenPrompt = { @MainActor [weak self] in await self?.confirmOpenPromptIfShown() ?? false }
    }

    func ensureTunnelUp() async {
        refreshTunnelStatus()
        if tunnel.status == .connected {
            usingSharedVPN = false
            return
        }
        tunnelBusy = true
        defer { tunnelBusy = false; refreshTunnelStatus() }

        // If the user already runs a VPN that reflects 10.7.0.1 back to this iPhone
        // (Clash Mi/mihomo, sing-box, Surge, Shadowrocket), share it instead of replacing it!
        if UserVPNLoopbackProbe.hasOtherVPN(), await UserVPNLoopbackProbe.returns() {
            usingSharedVPN = true
            tunnelProfileMissing = false
            statusMessage = L10n.t("tunnel.shared_vpn")
            recordTimeline("route=shared-vpn")
            return
        }
        usingSharedVPN = false

        statusMessage = L10n.t("ctrl.tunnel_starting")
        recordTimeline("tunnel-start")
        do {
            if tunnel.status != .connecting {
                try await tunnel.connect(displayName: "PhoneDive Tunnel")
            }
            // Wait until iOS reports the tunnel as connected (maximum 8 seconds).
            for _ in 0..<40 where tunnel.status != .connected {
                refreshTunnelStatus()
                try? await Task.sleep(for: .milliseconds(200))
            }
            if tunnel.status == .connected {
                statusMessage = L10n.t("ctrl.tunnel_connected")
                tunnelProfileMissing = false
                recordTimeline("tunnel-up")
            }
        } catch {
            lastError = error.localizedDescription
            lastFault = DiagnosticFault.vpnStart.traced(error.localizedDescription)
            statusMessage = L10n.f("ctrl.tunnel_error", error.localizedDescription)
            recordTimeline("tunnel-err")
        }
    }

    func stopTunnel() async {
        await disconnect()
        tunnel.disconnect()
        refreshTunnelStatus()
    }

    func probeLoopback() async -> DirectLoopbackConnector.ProbeReport? {
        await ensureTunnelUp()
        guard let nativeSessions, let pairingPersistence, let activeRoute else { return nil }
        return await DirectLoopbackConnector.probe(
            nativeSessions: nativeSessions,
            persistence: pairingPersistence,
            route: activeRoute,
            deviceID: reachableDevice?.id
        )
    }

    func startDiscovery() {
        guard initialized, let client, !availability.isRunning else { return }
        availability.start(
            source: { client.availability() },
            onValue: { [weak self] snapshot in
                guard let self else { return }
                self.devices = snapshot
                if !self.hasSession && !self.pairing {
                    if snapshot.contains(where: { $0.reachability == .reachable }) {
                        self.statusMessage = L10n.t("ctrl.reachable")
                    } else if !snapshot.isEmpty {
                        self.statusMessage = L10n.t("ctrl.waiting_tunnel")
                    }
                }
            },
            onEnd: { [weak self] _ in
                guard let self else { return }
                self.devices = self.devices.map {
                    var copy = $0
                    copy.reachability = .unavailable
                    return copy
                }
            }
        )
    }

    func startPairing() {
        guard !pairing, !hasSession else { return }
        pairing = true
        advertising = false
        pairingCode = nil
        pairingError = nil
        lastFault = nil
        justPaired = nil
        lastError = nil
        statusMessage = L10n.t("ctrl.preparing_code")
        recordTimeline("pair-start")
        // Official iOS 26/27 BGContinuedProcessingTask (with UIBackgroundTask fallback) keeps pairing alive in Settings.
        pairingBackground.begin { [weak self] in
            guard let self, self.pairing else { return }
            self.pairingError = L10n.t("pair.err_timeout")
            self.lastFault = .pairTimeout
            self.cancelPairing()
        }

        pairingTask = Task { [weak self] in
            guard let self else { return }
            var pairedOK = false
            defer {
                self.pairing = false
                self.pairingCode = nil
                self.pairingBackground.finish(success: pairedOK)
            }
            await self.prepare()
            self.startDiscovery()
            guard self.initialized, let client = self.client, !Task.isCancelled else {
                self.pairingError = L10n.t("pair.start_failed")
                return
            }
            do {
                let network = await NetworkKind.current()
                if network == .cellular || network == .offline {
                    lastFault = .pairWiFi
                    pairingError = L10n.t("fault.pd11.msg")
                    return
                }
                let authCenter = UNUserNotificationCenter.current()
                for try await event in client.pair(PairingRequest()) {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .advertising:
                        self.advertising = true
                        self.statusMessage = L10n.t("pair.advertising")
                    case .waitingForCodeEntry(let code):
                        let repeated = self.pairingCode == code.displayValue
                        self.pairingCode = code.displayValue
                        self.pairingBackground.update(.codeShown)
                        self.statusMessage = L10n.f("pair.enter_code", code.displayValue)
                        if repeated {
                            let content = UNMutableNotificationContent()
                            content.title = L10n.t("pair.notification_title")
                            content.body = L10n.f("pair.notification_body", code.displayValue)
                            let req = UNNotificationRequest(identifier: "phonedive.pair", content: content, trigger: nil)
                            try? await authCenter.add(req)
                        }
                    case .saving:
                        self.pairingCode = nil
                        self.pairingBackground.update(.saving)
                        self.statusMessage = L10n.t("pair.saving")
                        authCenter.removeDeliveredNotifications(withIdentifiers: ["phonedive.pair"])
                    case .paired(let device):
                        pairedOK = true
                        self.pairingBackground.update(.done)
                        if !self.devices.contains(where: { $0.id == device.id }) {
                            self.devices.append(device)
                        }
                        UserDefaults.standard.set(device.id.rawValue, forKey: self.lastDeviceIDKey)
                        self.justPaired = device
                        self.recordTimeline("pair-saved")
                        self.statusMessage = L10n.t("pair.paired_connecting")
                    }
                }
                // Connect at once, so the user does not need another tap.
                if let device = self.justPaired, !Task.isCancelled {
                    self.pairing = false
                    _ = await self.connect(to: device)
                }
            } catch {
                if !Task.isCancelled {
                    self.lastError = error.localizedDescription
                    self.pairingError = Self.friendlyPairingError(error)
                    self.lastFault = Self.mapPairingFault(error)
                    self.statusMessage = self.pairingError ?? L10n.t("pair.failed")
                    self.recordTimeline("pair-err")
                }
            }
        }
    }

    static func friendlyConnectError(_ error: Error) -> String {
        if let disc = error as? LoopbackDiscoveryError {
            switch disc {
            case .proxyIntercept: return L10n.t("fault.pd32.msg")
            case .localNetworkDenied: return L10n.t("connect.local_network")
            case .cellularOnly: return L10n.t("fault.pd30.msg")
            case .noServiceFound: return L10n.t("fault.pd31.msg")
            }
        }
        guard let e = error as? DeviceHubError else { return L10n.f("connect.failed", error.localizedDescription) }
        switch e {
        case .deviceOffline, .connectionLost: return L10n.t("connect.lost")
        case .deviceLocked: return L10n.t("connect.locked")
        case .deviceBusy: return L10n.t("connect.busy")
        case .developerModeDisabled: return L10n.t("connect.dev_mode_off")
        case .needsPairing, .corruptPairingRecord, .peerAuthenticationFailed: return L10n.t("connect.needs_pairing")
        case .localNetworkDenied: return L10n.t("connect.local_network")
        case .developerImageUnavailable, .developerImageIncompatible: return L10n.t("connect.dev_image")
        default: return L10n.f("connect.failed_detail", "\(e)")
        }
    }

    static func mapConnectFault(_ error: Error) -> DiagnosticFault {
        if let disc = error as? LoopbackDiscoveryError {
            switch disc {
            case .proxyIntercept: return .proxyIntercept
            case .localNetworkDenied: return .localNetwork
            case .cellularOnly: return .cellularOnly
            case .noServiceFound(let n): return DiagnosticFault.controlsNotRunning.traced("tried \(n) ports")
            }
        }
        if let e = error as? DeviceHubError {
            switch e {
            case .developerModeDisabled: return .devModeOff
            case .developerImageUnavailable, .developerImageIncompatible: return .ddiMissing
            case .peerAuthenticationFailed, .needsPairing, .corruptPairingRecord: return .pairingStale
            case .localNetworkDenied: return .localNetwork
            case .deviceLocked: return .deviceLocked
            case .deviceBusy: return .busyController
            default: return DiagnosticFault.controlsNotRunning.traced("\(e)")
            }
        }
        return DiagnosticFault.controlsNotRunning.traced(error.localizedDescription)
    }

    private static func mapPairingFault(_ error: Error) -> DiagnosticFault {
        let text = "\(error) \(error.localizedDescription)".lowercased()
        if text.contains("timedout") || text.contains("timed out") { return .pairTimeout }
        if text.contains("local") && text.contains("network") { return .localNetwork }
        return DiagnosticFault.pairRejected.traced(error.localizedDescription)
    }

    private static func friendlyPairingError(_ error: Error) -> String {
        let text = "\(error) \(error.localizedDescription)".lowercased()
        if text.contains("incorrect") { return L10n.t("pair.err_wrong_code") }
        if text.contains("timedout") || text.contains("timed out") { return L10n.t("pair.err_timeout") }
        if text.contains("rejected") || text.contains("cancel") { return L10n.t("pair.err_cancelled") }
        return L10n.f("pair.err_generic", error.localizedDescription)
    }

    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        pairing = false
        pairingCode = nil
        pairingBackground.finish(success: false)
    }

    /// Downloads the pinned Xcode 27.3 Cryptex1 Developer Disk Image (~20.5 MB) **before** starting
    /// the local loopback VPN (with HTTP Range resume across 3 mirrors so the user's own VPN stays up),
    /// personalizes it with Apple's TSS server, installs it over the paired loopback connection, and connects.
    func prepareDeveloperImage() async -> Bool {
        guard !preparingDDI, let target = reachableDevice ?? devices.first else { return false }
        preparingDDI = true
        ddiStage = .download
        ddiDownloadPercent = 0
        lastError = nil
        lastFault = nil
        statusMessage = L10n.t(DDIPreparationStage.download.localizationKey)
        recordTimeline("ddi-prepare-start")
        UIApplication.shared.isIdleTimerDisabled = true

        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            skyphone_set_ddi_dir(nil)
            preparingDDI = false
        }

        // Step 1: Pre-VPN resumable download across 3 mirrors (preserves the user's own VPN if needed).
        // If PhoneDive's own loopback tunnel is already active (e.g. after PairingSheet Step 1), stop it
        // first so the user's normal internet or own VPN handles the download; connect(to:) brings it back up.
        if !usingSharedVPN && (tunnelStatus == .connected || tunnelStatus == .connecting || tunnelStatus == .reasserting) {
            await stopTunnel()
            let stopDeadline = ContinuousClock.now.advanced(by: .milliseconds(1500))
            while tunnel.status != .disconnected && tunnel.status != .invalid && ContinuousClock.now < stopDeadline {
                refreshTunnelStatus()
                try? await Task.sleep(for: .milliseconds(100))
            }
            refreshTunnelStatus()
        }
        do {
            let stagedDir = try await DDIStaging.stage { [weak self] pct in
                Task { @MainActor [weak self] in
                    guard let self, self.preparingDDI else { return }
                    self.ddiDownloadPercent = pct
                    self.statusMessage = L10n.f("ddi.downloading_pct", pct)
                }
            }
            stagedDir.path.withCString { skyphone_set_ddi_dir($0) }
            recordTimeline("ddi-staged-pre-vpn")
        } catch is CancellationError {
            return false
        } catch {
            // Fall back cleanly to Rust's built-in 3-mirror downloader inside the tunnel.
            recordTimeline("ddi-pre-vpn-fallback")
        }

        ddiStage = .connecting
        statusMessage = L10n.t(DDIPreparationStage.connecting.localizationKey)
        let token = target.id.rawValue.withCString { skyphone_prepare_ddi($0) }
        guard token != 0 else {
            lastFault = .ddiFailed
            lastError = L10n.t("fault.pd42.msg")
            return false
        }
        defer { skyphone_finish_ddi(token) }

        let armed = skyphone_arm_ddi(token)
        guard armed else {
            lastFault = .ddiFailed
            lastError = L10n.t("fault.pd42.msg")
            return false
        }

        let pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let raw = skyphone_ddi_stage(token)
                if let stage = DDIPreparationStage(rawValue: raw), let self, self.ddiStage != stage {
                    self.ddiStage = stage
                    self.statusMessage = L10n.t(stage.localizationKey)
                    self.recordTimeline("ddi-\(stage)")
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { pollTask.cancel() }

        let ok = await connect(to: target)
        if ok {
            DDIStaging.discard()
            needsDDIPreparation = false
            lastFault = nil
            recordTimeline("ddi-ready")
        } else {
            var buf = [UInt8](repeating: 0, count: 512)
            let n = skyphone_ddi_failure(token, &buf, buf.count)
            let detail = n > 0 ? (String(bytes: buf.prefix(n), encoding: .utf8) ?? "") : ""
            lastFault = DiagnosticFault.ddiFailed.traced(detail)
            recordTimeline("ddi-failed")
        }
        return ok
    }

    /// Starts the guided cellular startup flow inside a tracked task so `cancelGuidedCellular()`
    /// immediately aborts polling and never overwrites status after dismissal.
    func startGuidedCellular() {
        guard !connecting, cellularStep == .none, !devices.isEmpty else { return }
        cellularTask?.cancel()
        cellularTask = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { self.cellularTask = nil }
            return await self.connectGuidedCellular()
        }
    }

    /// Guided cellular startup: iOS refuses new loopback developer connections on cellular alone,
    /// but keeps an already-opened loopback session alive after 5G/LTE returns.
    /// Guides the owner through toggling Airplane Mode on for a moment, connects offline, then waits for 5G to return.
    func connectGuidedCellular() async -> Bool {
        guard !connecting, cellularStep == .none, !devices.isEmpty else { return false }
        lastError = nil
        lastFault = nil
        cellularStep = .turnOnAirplane
        statusMessage = L10n.t("cellular.step.turn_on")
        recordTimeline("cellular-guide-start")

        // 1. Wait up to 35s for user to turn on Airplane Mode (or join Wi-Fi) and return to PhoneDive.
        let offDeadline = ContinuousClock.now.advanced(by: .seconds(35))
        var leftCellular = false
        while !Task.isCancelled && cellularStep != .none && ContinuousClock.now < offDeadline {
            let kind = await NetworkKind.current(timeoutMs: 250)
            lastNetworkKind = kind
            if kind != .cellular && kind != .unknown && UIApplication.shared.applicationState == .active {
                leftCellular = true
                break
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard !Task.isCancelled && cellularStep != .none else {
            cellularStep = .none
            return false
        }
        guard leftCellular else {
            cellularStep = .none
            lastFault = .cellularOnly
            lastError = L10n.t("cellular.timeout")
            statusMessage = lastError!
            return false
        }

        // 2. Open the paired loopback link while offline / on Wi-Fi.
        let cameFromWiFi = (lastNetworkKind == .wifi)
        cellularStep = .connectingOffline
        statusMessage = L10n.t("cellular.step.connecting")
        try? await Task.sleep(for: .milliseconds(550))
        guard !Task.isCancelled && cellularStep != .none else {
            cellularStep = .none
            return false
        }
        let connected = await connect()
        guard connected, !Task.isCancelled, cellularStep != .none else {
            cellularStep = .none
            return false
        }
        if cameFromWiFi {
            cellularStep = .none
            recordTimeline("cellular-joined-wifi")
            return true
        }

        // 3. Prompt user to turn Airplane Mode off so 5G/LTE returns while the paired link stays alive.
        cellularStep = .turnOffAirplane
        statusMessage = L10n.t("cellular.step.turn_off")
        let onDeadline = ContinuousClock.now.advanced(by: .seconds(35))
        var backOnline = false
        while !Task.isCancelled && cellularStep != .none && ContinuousClock.now < onDeadline {
            let kind = await NetworkKind.current(timeoutMs: 250)
            lastNetworkKind = kind
            if (kind == .cellular || kind == .wifi) && UIApplication.shared.applicationState == .active {
                backOnline = true
                break
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard !Task.isCancelled && cellularStep != .none else {
            cellularStep = .none
            return isReady
        }
        guard backOnline else {
            cellularStep = .none
            lastError = L10n.t("cellular.restore_hint")
            statusMessage = lastError!
            return isReady
        }

        cellularStep = .verifying
        statusMessage = L10n.t("cellular.step.verifying")
        try? await Task.sleep(for: .milliseconds(350))
        cellularStep = .none
        recordTimeline("cellular-live-ok")
        return isReady
    }

    func cancelGuidedCellular() {
        cellularTask?.cancel()
        cellularTask = nil
        cellularStep = .none
    }

    func forgetAllPairings() async {
        cancelGuidedCellular()
        await disconnect()
        guard let client else { return }
        for d in devices {
            try? await client.forget(d.id)
        }
        devices = []
        UserDefaults.standard.removeObject(forKey: lastDeviceIDKey)
        statusMessage = L10n.t("ctrl.pairings_cleared")
    }

    func connect(to device: DeviceSummary? = nil) async -> Bool {
        if connecting {
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while connecting && !Task.isCancelled && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(80))
            }
            return isReady && !Task.isCancelled
        }
        if isReady { return true }
        guard !sharingDisplay else { return false }
        if hasSession && !connecting { await disconnect() }
        guard initialized, let client else {
            lastError = L10n.t("ctrl.not_initialized")
            return false
        }
        guard !connecting else { return false }
        connecting = true
        lastError = nil
        lastFault = nil
        needsDDIPreparation = false
        recordTimeline("connect-start")
        BackgroundKeepAlive.shared.acquire("connect")
        defer { BackgroundKeepAlive.shared.release("connect") }

        // Check Developer Mode early before burning time on sockets.
        if DeveloperModeProbe.enabled() == false {
            connecting = false
            lastFault = .devModeOff
            lastError = L10n.t("connect.dev_mode_off")
            statusMessage = lastError!
            recordTimeline("devmode-off")
            return false
        }

        // Kick off lo0 Bonjour port lookup and network check concurrently with tunnel startup.
        async let portHintsTask = LoopbackPortFinder.look(timeout: 1.2)
        async let netKindTask = NetworkKind.current()
        await ensureTunnelUp()
        // Discovery ends when the tunnel or the network changes. Start it again if it stopped.
        startDiscovery()
        let portHints = await portHintsTask
        lastNetworkKind = await netKindTask

        guard !devices.isEmpty else {
            connecting = false
            lastError = L10n.t("ctrl.not_paired")
            statusMessage = lastError!
            return false
        }

        let wanted = device?.id ?? reachableDevice?.id
        func reachable() -> DeviceSummary? {
            devices.first { $0.reachability == .reachable && (wanted == nil || $0.id == wanted) }
                ?? devices.first { $0.reachability == .reachable }
        }

        // Fast Path 1: Dynamic loopback (`10.7.0.1:<discovered-port>`) via lo0 Bonjour -> cached -> 49152 -> sweep.
        if let nativeSessions, let pairingPersistence, let activeRoute, tunnelConnected, reachable() == nil {
            statusMessage = L10n.t("ctrl.connecting_direct")
            beginBackgroundLease()
            do {
                let outcome = try await DirectLoopbackConnector.connectDiscoveringPort(
                    nativeSessions: nativeSessions,
                    persistence: pairingPersistence,
                    route: activeRoute,
                    deviceID: wanted,
                    hints: portHints,
                    allowSweep: true,
                    onStatus: { [weak self] msg in
                        Task { @MainActor in self?.statusMessage = msg }
                    }
                )
                discoveredPort = outcome.port
                lastTransportMode = outcome.swept ? "loopback-sweep:\(outcome.port)" : "loopback:\(outcome.port)"
                recordTimeline("connected-\(lastTransportMode)")
                return await attachSession(outcome.session, name: outcome.session.device.name)
            } catch let e as DeviceHubError where e == .developerImageUnavailable || e == .developerImageIncompatible {
                connecting = false
                needsDDIPreparation = true
                lastFault = .ddiMissing
                lastError = Self.friendlyConnectError(e)
                statusMessage = lastError!
                recordTimeline("ddi-missing")
                endBackgroundLease()
                return false
            } catch let e as LoopbackDiscoveryError where e == .proxyIntercept {
                connecting = false
                lastFault = .proxyIntercept
                lastError = Self.friendlyConnectError(e)
                statusMessage = lastError!
                recordTimeline("proxy-intercept")
                endBackgroundLease()
                return false
            } catch {
                NSLog("PhoneDive: dynamic loopback connect failed (\(error)), falling back to Bonjour")
                recordTimeline("loopback-fallback")
            }
        }

        // Fast Path 2 / Fallback: Bonjour discovery (bounded to 5s).
        statusMessage = L10n.t("ctrl.looking")
        let findDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while reachable() == nil {
            if ContinuousClock.now > findDeadline { break }
            try? await Task.sleep(for: .milliseconds(200))
        }

        if let target = reachable() {
            statusMessage = L10n.f("ctrl.connecting_to", target.name)
            beginBackgroundLease()
            do {
                let newSession = try await client.connect(target.id)
                lastTransportMode = "bonjour"
                recordTimeline("connected-bonjour")
                return await attachSession(newSession, name: target.name)
            } catch {
                connecting = false
                if let e = error as? DeviceHubError,
                   e == .developerImageUnavailable || e == .developerImageIncompatible {
                    needsDDIPreparation = true
                }
                lastFault = Self.mapConnectFault(error)
                lastError = Self.friendlyConnectError(error)
                statusMessage = lastError!
                recordTimeline("bonjour-err")
                endBackgroundLease()
                return false
            }
        }

        // Final dynamic loopback retry once tunnel routes settle.
        if let nativeSessions, let pairingPersistence, let activeRoute, tunnelConnected {
            beginBackgroundLease()
            do {
                let outcome = try await DirectLoopbackConnector.connectDiscoveringPort(
                    nativeSessions: nativeSessions,
                    persistence: pairingPersistence,
                    route: activeRoute,
                    deviceID: wanted,
                    hints: nil,
                    allowSweep: true
                )
                discoveredPort = outcome.port
                lastTransportMode = outcome.swept ? "loopback-sweep:\(outcome.port)" : "loopback:\(outcome.port)"
                recordTimeline("connected-retry-\(outcome.port)")
                return await attachSession(outcome.session, name: outcome.session.device.name)
            } catch {
                connecting = false
                if let e = error as? DeviceHubError,
                   e == .developerImageUnavailable || e == .developerImageIncompatible {
                    needsDDIPreparation = true
                }
                lastFault = Self.mapConnectFault(error)
                lastError = Self.friendlyConnectError(error)
                statusMessage = lastError!
                recordTimeline("retry-err")
                endBackgroundLease()
                return false
            }
        }

        connecting = false
        lastFault = lastNetworkKind == .cellular ? .cellularOnly : .controlsNotRunning
        lastError = lastNetworkKind == .cellular ? L10n.t("fault.pd30.msg") : L10n.t("ctrl.unreachable")
        statusMessage = lastError!
        return false
    }

    private func attachSession(_ newSession: DeviceSession, name: String, keepCaptureOnFailure: Bool = false) async -> Bool {
        session = newSession
        UserDefaults.standard.set(newSession.device.id.rawValue, forKey: lastDeviceIDKey)
        inputReady = false
        if !keepCaptureOnFailure {
            latestFrame = nil
        }
        statusMessage = L10n.f("ctrl.connected_to", name)

        framesTask = Task { [weak self] in
            for await frame in newSession.frames {
                guard let self, !Task.isCancelled else { break }
                if !self.sharingDisplay { self.publishFrame(frame) }
            }
        }

        eventsTask = Task { [weak self] in
            do {
                for try await update in newSession.events {
                    guard let self, !Task.isCancelled else { break }
                    self.handleSessionUpdate(update)
                    if case .ended = update.event {
                        if self.nativePNGPaused && !self.sharingDisplay {
                            await self.detachControlSessionOnly()
                        } else {
                            await self.disconnect()
                        }
                        return
                    }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.lastError = error.localizedDescription
                self.statusMessage = L10n.f("ctrl.session_ended", error.localizedDescription)
                if self.nativePNGPaused && !self.sharingDisplay {
                    await self.detachControlSessionOnly()
                } else {
                    await self.disconnect()
                }
            }
        }

        // Wait up to 4 seconds for inputReady (and first frame unless external capture paused native PNGs).
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !Task.isCancelled && hasSession && ContinuousClock.now < deadline && !isReady {
            try? await Task.sleep(for: .milliseconds(100))
        }
        connecting = false
        guard isReady, !Task.isCancelled else {
            lastError = lastError ?? L10n.t("ctrl.disconnected")
            statusMessage = lastError!
            if keepCaptureOnFailure {
                await detachControlSessionOnly()
            } else {
                await disconnect()
            }
            return false
        }
        return true
    }

    @ObservationIgnored private var lastLoggedPhase = ""

    /// Writes each new connection phase one time. The `ready` phase repeats with every screen picture.
    private func logSessionChange(_ event: DeviceSessionEvent) {
        let line: String
        switch event {
        case .phaseChanged(let phase): line = "phase \(phase)"
        case .hidReadinessChanged(let readiness): line = "touch \(readiness)"
        case .ended(let error): line = "ended \(error.map { String(describing: $0) } ?? "")"
        default: return
        }
        guard line != lastLoggedPhase else { return }
        lastLoggedPhase = line
        DiagnosticsLog.shared.write("session: \(line)")
    }

    private func handleSessionUpdate(_ update: SessionUpdate) {
        logSessionChange(update.event)
        switch update.event {
        case .phaseChanged(let phase):
            statusMessage = phase.title
        case .hidReadinessChanged(let readiness):
            inputReady = (readiness == .ready)
            if inputReady { statusMessage = L10n.t("ctrl.live") }
        case .ended(let error):
            inputReady = false
            if let error {
                lastError = error.localizedDescription
                statusMessage = L10n.f("ctrl.ended", error.localizedDescription)
            } else {
                statusMessage = L10n.t("ctrl.disconnected")
            }
        default:
            break
        }
    }

    /// Drops only the paired HID/RSD session while preserving external capture (`nativePNGPaused` /
    /// ScreenCaptureKit / WebRTC) so silent control recovery can replace it without tearing down the call.
    private func detachControlSessionOnly() async {
        launcher.cancel()
        eventsTask?.cancel(); eventsTask = nil
        framesTask?.cancel(); framesTask = nil
        let previous = session
        session = nil
        inputReady = false
        lastMutationAxMs = 0
        lastAxVisualHash = 0
        lastAxSnapshot = nil
        lastAxSeqSeen = 0
        cachedObservation = nil
        lastLoggedAxMode = ""
        phonedive_cancel_fast_op(0)
        await previous?.disconnect()
    }

    func disconnect() async {
        sharingEnded?()
        endDisplaySharing()
        launcher.cancel()
        eventsTask?.cancel(); eventsTask = nil
        framesTask?.cancel(); framesTask = nil
        let previous = session
        session = nil
        latestFrame = nil
        inputReady = false
        connecting = false
        lastMutationAxMs = 0
        lastAxVisualHash = 0
        lastAxSnapshot = nil
        lastAxSeqSeen = 0
        cachedObservation = nil
        lastLoggedAxMode = ""
        setNativePNGPaused(false)
        phonedive_cancel_fast_op(0)
        endBackgroundLease()
        await previous?.disconnect()
    }

    // MARK: - Observation (Native iOS UI Tree + Apple Vision OCR Hybrid)

    /// Marks that an on-screen mutation just occurred and kicks off a debounced `remoteAXService`
    /// dump immediately so it overlaps with `waitUntilSettled(...)` instead of adding serial latency.
    func markScreenMutated() {
        guard uiTreeEnabled, uiTree.isAvailable else { return }
        lastMutationAxMs = uiTree.nowMs()
        _ = uiTree.requestRefresh(force: false)
    }

    private func fetchUITreeSnapshot(for frame: RemoteDisplayFrame, visualHash: UInt64, maxWaitMs: Int) async -> UITreeSnapshot? {
        guard uiTreeEnabled, uiTree.isAvailable else { return nil }
        let postMutationMin: UInt64 = lastMutationAxMs > 0 ? (lastMutationAxMs + 150) : 0

        // Fast 0 ms path: exact same visual frame and already newer than our last mutation.
        if let cached = lastAxSnapshot,
           visualHash != 0,
           visualHash == lastAxVisualHash,
           cached.arrivedMs >= postMutationMin {
            return cached
        }

        // If the native AX worker is not connected yet or caller asked for non-blocking capture, never stall (Action #22).
        let workerHealthy = uiTree.isConnected || uiTree.latestArrivedMs > 0
        let effectiveWait = workerHealthy ? max(0, maxWaitMs) : 0

        // Visual frame changed (e.g. manual user tap/scroll) or post-mutation: require a newer dump.
        let visualChanged = (visualHash != 0 && lastAxVisualHash != 0 && visualHash != lastAxVisualHash)
        let prevArrived = lastAxSnapshot?.arrivedMs ?? 0
        let minArrived: UInt64 = visualChanged
            ? max(postMutationMin, prevArrived + 1)
            : postMutationMin

        let snap = await uiTree.captureFresh(
            minArrivedMs: minArrived,
            maxWaitMs: effectiveWait,
            forceRequest: false
        )
        if let snap {
            lastAxSnapshot = snap
            lastAxSeqSeen = max(lastAxSeqSeen, snap.seq)
            if visualHash != 0 { lastAxVisualHash = visualHash }
            if !snap.frontApp.isEmpty { activeAppHint = snap.frontApp }
            let tag = "ax_tree:\(snap.elements.count)"
            if lastLoggedAxMode != tag {
                lastLoggedAxMode = tag
                DiagnosticsLog.shared.write("ui-tree: native AX (\(snap.elements.count) elems, app=\(snap.frontApp), \(Int(snap.width))x\(Int(snap.height)))")
            }
            return snap
        }

        let fallbackTag = "ocr:\(uiTree.statusSummary)"
        if lastLoggedAxMode != fallbackTag {
            lastLoggedAxMode = fallbackTag
            DiagnosticsLog.shared.write("ui-tree: OCR fallback (\(uiTree.statusSummary))")
        }
        return nil
    }

    func observe(includeImage: Bool = true, maxDim: CGFloat = 960, quality: CGFloat = 0.78, annotateSoM: Bool = true) async -> ScreenObservation? {
        guard let frame = latestFrame else { return nil }
        return await observe(
            frame: frame,
            includeImage: includeImage,
            maxDim: maxDim,
            quality: quality,
            annotateSoM: annotateSoM
        )
    }

    func observe(
        frame: RemoteDisplayFrame,
        includeImage: Bool = false,
        maxDim: CGFloat = 960,
        quality: CGFloat = 0.78,
        annotateSoM: Bool = false,
        uiTreeWaitMs: Int = 120
    ) async -> ScreenObservation {
        let rev = screenRevision
        // Reuse cached observation for the exact same frame revision to eliminate duplicate OCR/encoding (Action #23).
        if let cached = cachedObservation,
           cached.revision == rev,
           (!includeImage || (cached.includeImage && cached.som == annotateSoM && cached.maxDim == maxDim && cached.quality == quality)) {
            return cached.obs
        }
        let hash = ViewportSample.from(frame.image)?.visualHash ?? 0
        let axSnap = await fetchUITreeSnapshot(for: frame, visualHash: hash, maxWaitMs: uiTreeWaitMs)
        let obs = await VisionEngine.analyze(
            cgImage: frame.image,
            appHint: activeAppHint,
            uiTree: axSnap,
            includeImage: includeImage,
            maxDim: maxDim,
            quality: quality,
            annotateSoM: annotateSoM,
            screenRevision: rev,
            visualHash: hash
        )
        cachedObservation = (rev, includeImage, annotateSoM, maxDim, quality, obs)
        return obs
    }

    /// Ultra-fast (<1 ms) downsampled grayscale viewport snapshot excluding the Dynamic Island / Home Indicator.
    func currentViewportSample() -> ViewportSample? {
        guard let frame = latestFrame else { return nil }
        return ViewportSample.from(frame.image)
    }

    /// Event-driven pixel-stability barrier: watches every incoming native frame (~10-15 FPS)
    /// and returns immediately once the UI animation settles (zero hardcoded sleeps, zero OCR polling).
    func waitUntilSettled(
        before: ViewportSample?,
        action: ScreenSettleTracker.ActionKind
    ) async -> SettleResult? {
        guard let currentFrame = latestFrame else { return nil }
        let startMono = ProcessInfo.processInfo.systemUptime
        let beforeSample = before ?? ViewportSample.from(currentFrame.image)
        guard let beforeSample else { return nil }

        var tracker = ScreenSettleTracker(before: beforeSample, action: action, startedAt: startMono)
        var settledFrame = currentFrame

        // If the screen already began changing during the HID gesture or app launch, ingest it immediately.
        if before != nil, let initialSample = ViewportSample.from(currentFrame.image) {
            let initialDiff = ViewportDiff.between(beforeSample, initialSample)
            if initialDiff.hasMeaningfulChange {
                tracker.ingest(initialSample, at: ProcessInfo.processInfo.systemUptime)
            }
        }

        if !tracker.isSettled {
            let waiterID = UUID()
            let (stream, continuation) = AsyncStream<RemoteDisplayFrame?>.makeStream(bufferingPolicy: .bufferingNewest(4))
            frameWaiters[waiterID] = { frame in
                continuation.yield(frame)
            }
            let tickTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(40))
                    continuation.yield(nil)
                }
            }
            defer {
                frameWaiters.removeValue(forKey: waiterID)
                tickTask.cancel()
                continuation.finish()
            }

            for await maybeFrame in stream {
                if Task.isCancelled { break }
                let now = ProcessInfo.processInfo.systemUptime
                if let frame = maybeFrame {
                    settledFrame = frame
                    let img = frame.image
                    let sample = await Task.detached(priority: .userInitiated) {
                        ViewportSample.from(img)
                    }.value
                    if let sample {
                        tracker.ingest(sample, at: ProcessInfo.processInfo.systemUptime)
                    } else {
                        tracker.tick(at: now)
                    }
                } else {
                    tracker.tick(at: now)
                }
                if tracker.isSettled { break }
            }
        }

        let endMono = tracker.settledAt ?? ProcessInfo.processInfo.systemUptime
        let reason: ScreenSettleTracker.SettleReason
        if case .settled(let r) = tracker.state {
            reason = r
        } else {
            reason = .maxCeilingReached
        }
        let firstDeltaMs = tracker.firstChangeAt.map { Int(round(max(0, $0 - startMono) * 1000.0)) }
        let settleMs = Int(round(max(0, endMono - startMono) * 1000.0))
        return SettleResult(
            frame: settledFrame,
            sample: tracker.lastSample,
            reason: reason,
            settleMs: settleMs,
            firstDeltaMs: firstDeltaMs,
            framesObserved: tracker.framesObserved,
            didChange: tracker.didChangeFromBefore
        )
    }

    /// Verifies whether the next command in a multi-step batch can execute immediately without a model round-trip (Action #20).
    func nextBatchObservation(after cmd: Cmd, next: Cmd, on obs: ScreenObservation) async -> ScreenObservation? {
        if cmd.isDrawing && next.isDrawing {
            return obs
        }
        if obs.calculatorKey(cmd) != nil && obs.calculatorKey(next) != nil {
            let revision = receivedFrames
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(320))
            while receivedFrames == revision && ContinuousClock.now < deadline && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard isReady, !Task.isCancelled, receivedFrames > revision, let frame = latestFrame else { return nil }
            let fresh = await observe(frame: frame, uiTreeWaitMs: 120)
            return BatchPolicy.canContinue(after: cmd, next: next, before: obs, fresh: fresh) ? fresh : nil
        }
        // Predictable form/search/typing chains (`tap field -> type`, `type -> enter/key`, `type -> tap next field`).
        let isPredictableTextChain =
            (cmd.verb == "tap" && ["type", "replace", "type_enter"].contains(next.verb))
            || (["type", "replace"].contains(cmd.verb) && ["enter", "key", "hide_keyboard", "tap"].contains(next.verb))
        guard isPredictableTextChain else { return nil }
        try? await Task.sleep(for: .milliseconds(cmd.verb == "tap" ? 160 : 60))
        guard isReady, !Task.isCancelled, let frame = latestFrame else { return nil }
        let fresh = await observe(frame: frame, uiTreeWaitMs: 100)
        return BatchPolicy.canContinue(after: cmd, next: next, before: obs, fresh: fresh) ? fresh : nil
    }

    // MARK: - Command Execution (Strict Serial HID Queue + AppService + Teleport)

    private func withHIDLock<T>(_ work: () async -> T) async -> T {
        if hidBusy {
            await withCheckedContinuation { cont in
                hidWaiters.append(cont)
            }
        }
        hidBusy = true
        defer {
            if !hidWaiters.isEmpty {
                let next = hidWaiters.removeFirst()
                next.resume()
            } else {
                hidBusy = false
            }
        }
        return await work()
    }

    func execute(_ cmd: Cmd, observation: ScreenObservation?) async -> ActionOutcome {
        // Independent non-HID commands (app discovery, device status, clipboard, direct bundle open without tap)
        // never block or contend with the physical touch/keyboard HID queue (Action #32).
        if cmd.verb == "device_info" {
            return ActionOutcome(ok: true, note: LocalTools.deviceSummary(activeApp: activeAppHint))
        }
        if cmd.verb == "list_apps" {
            let q = cmd.text ?? ""
            return ActionOutcome(ok: true, note: AppCatalog.formatListResponse(query: q, installedApps: launcher.installedApps(), limit: 25))
        }
        if cmd.verb == "set_clip", let txt = cmd.text {
            UIPasteboard.general.string = txt
            return ActionOutcome(ok: true, note: "copied \"\(txt.prefix(40))\" to clipboard")
        }
        return await withHIDLock {
            guard !Task.isCancelled, self.isReady || !cmd.mutating else {
                return ActionOutcome(ok: false, note: "control unavailable or action cancelled")
            }
            let outcome = await self.executeUnlocked(cmd, observation: observation)
            if outcome.ok && cmd.mutating {
                self.markScreenMutated()
            }
            return outcome
        }
    }

    private func executeUnlocked(_ cmd: Cmd, observation: ScreenObservation?) async -> ActionOutcome {
        // 1. Instant URL-scheme teleports first (plus clipboard write & deterministic WhatsApp/appsearch)
        if cmd.verb == "set_clip", let txt = cmd.text {
            UIPasteboard.general.string = txt
            return ActionOutcome(ok: true, note: "copied \"\(txt.prefix(40))\" to clipboard")
        }
        if cmd.verb == "whatsapp", let target = cmd.text {
            let digits = target.filter { $0.isNumber }
            let msg = cmd.word ?? ""
            if digits.count >= 7 {
                let enc = msg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? msg
                let url = msg.isEmpty ? "whatsapp://send?phone=\(digits)" : "whatsapp://send?phone=\(digits)&text=\(enc)"
                if await Teleport.openURL(url) {
                    activeAppHint = "WhatsApp"
                    lastTargetBundleID = "net.whatsapp.WhatsApp"
                    return ActionOutcome(ok: true, note: msg.isEmpty ? "opened WhatsApp chat for \(digits)" : "opened WhatsApp chat for \(digits) with prefilled draft (not sent)")
                }
            }
            // Contact name given: launch WhatsApp and run deterministic in-app search for the contact!
            let openRes = await openApp(named: "WhatsApp")
            guard openRes.ok else { return openRes }
            let settled = await waitUntilSettled(before: currentViewportSample(), action: .appLaunch)
            let obs = settled != nil ? await observe(frame: settled!.frame, includeImage: false, annotateSoM: false) : await observe(includeImage: false, annotateSoM: false)
            let searchRes = await performInAppSearch(query: target, observation: obs)
            guard searchRes.ok else {
                return ActionOutcome(ok: false, note: "WhatsApp -> \(searchRes.note)")
            }
            guard !msg.isEmpty else {
                return ActionOutcome(ok: true, note: "WhatsApp -> \(searchRes.note)")
            }
            // Do not silently drop `msg`: wait for search results, require a UNIQUE matching contact row,
            // and type draft without sending (never guess when multiple contacts match — Action #10).
            let resultsSettled = await waitUntilSettled(before: currentViewportSample(), action: .tapOrGesture)
            let resultsObs = resultsSettled != nil
                ? await observe(frame: resultsSettled!.frame, includeImage: false, annotateSoM: false)
                : await observe(includeImage: false, annotateSoM: false)
            if let resultsObs {
                let candidates = resultsObs.elements.filter { el in
                    el.enabled && !el.editable && el.gridY > 190 && el.gridY < 750 && !el.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                switch TargetResolver.resolve(
                    query: target,
                    in: candidates,
                    label: \.label,
                    enabled: \.enabled,
                    preferInteractive: \.isInteractive,
                    allowSubstring: true
                ) {
                case .unique(let row):
                    let tapOut = await executeUnlocked(Cmd(verb: "tap", nums: [row.gridX, row.gridY], raw: "tap \(row.gridX) \(row.gridY)"), observation: nil)
                    if tapOut.ok {
                        let chatSettled = await waitUntilSettled(before: currentViewportSample(), action: .tapOrGesture)
                        let chatObs = chatSettled != nil
                            ? await observe(frame: chatSettled!.frame, includeImage: false, annotateSoM: false)
                            : await observe(includeImage: false, annotateSoM: false)
                        if let chatObs,
                           let compose = chatObs.elements.first(where: { el in
                               let l = Words.norm(el.label)
                               return el.enabled && (el.editable || (el.gridY > 750 && (l.contains("message") || l.contains("رساله") || l.contains("اكتب"))))
                           }),
                           let session, let frame = latestFrame {
                            let cw = Double(frame.image.width), ch = Double(frame.image.height)
                            try? await session.command(.tap(TargetPixelPoint(x: Double(compose.gridX) / 1000.0 * cw, y: Double(compose.gridY) / 1000.0 * ch)))
                            try? await Task.sleep(for: .milliseconds(250))
                            try? await typeText(session: session, text: msg)
                            return ActionOutcome(ok: true, note: "opened WhatsApp chat with \"\(row.label)\" and typed draft \"\(msg.prefix(40))\" (not sent yet)")
                        }
                        return ActionOutcome(ok: false, note: "opened WhatsApp chat with \"\(row.label)\", but could not find compose box to type \"\(msg.prefix(40))\" — tap the message input and call `type`")
                    }
                case .ambiguous(let matches):
                    let choices = matches.prefix(5).map { "#\($0.id) \"\($0.label)\"" }.joined(separator: ", ")
                    return ActionOutcome(ok: false, note: "ambiguous WhatsApp contact \"\(target)\" — multiple matches: \(choices). Ask the user or tap the exact #N contact, then type the draft.")
                case .notFound:
                    break
                }
            }
            return ActionOutcome(ok: false, note: "searched WhatsApp for \"\(target)\", but no unique matching contact appeared — tap the right contact on screen, then type the message")
        }
        if cmd.verb == "appsearch", let appName = cmd.text, let query = cmd.word {
            let before = currentViewportSample()
            let openRes = await openApp(named: appName)
            guard openRes.ok else { return openRes }
            let settled = await waitUntilSettled(before: before, action: .appLaunch)
            let fresh = settled != nil ? await observe(frame: settled!.frame, includeImage: false, annotateSoM: false) : await observe(includeImage: false, annotateSoM: false)
            let searchRes = await performInAppSearch(query: query, observation: fresh)
            return ActionOutcome(ok: searchRes.ok, note: "\(openRes.note) -> \(searchRes.note)")
        }
        if let res = await Teleport.executeTeleport(cmd, launcher: launcher) {
            if res.ok {
                activeAppHint = cmd.text ?? cmd.verb
                if let bundle = Self.teleportBundleID(for: cmd.verb) {
                    lastTargetBundleID = bundle
                }
            }
            return ActionOutcome(ok: res.ok, note: res.note)
        }

        // 2a. Instant local info / app discovery commands (work even if emitted inside run_commands)
        if cmd.verb == "device_info" {
            return ActionOutcome(ok: true, note: LocalTools.deviceSummary(activeApp: activeAppHint))
        }
        if cmd.verb == "list_apps" {
            let q = cmd.text ?? ""
            return ActionOutcome(ok: true, note: AppCatalog.formatListResponse(query: q, installedApps: launcher.installedApps(), limit: 25))
        }

        // 2. Direct app open (+ optional compound `open "App" -> "Tab"`)
        if cmd.verb == "open", let appName = cmd.text {
            let beforeSample = currentViewportSample()
            let outcome = await openApp(named: appName)
            if outcome.ok, let targetTab = cmd.word, !targetTab.isEmpty {
                let settled = await waitUntilSettled(before: beforeSample, action: .appLaunch)
                let fresh: ScreenObservation?
                if let settled {
                    fresh = await observe(frame: settled.frame, includeImage: false, annotateSoM: false)
                } else {
                    fresh = await observe(includeImage: false, annotateSoM: false)
                }
                guard let fresh, let el = fresh.uniqueTarget(targetTab) else {
                    return ActionOutcome(ok: false, note: "\(outcome.note). No unique enabled tab named \(targetTab).")
                }
                let tap = Cmd(verb: "tap", ref: el.id, raw: "tap #\(el.id)")
                guard isReady, !Task.isCancelled, SafetyGuard.risk(for: tap, observation: fresh) == nil else {
                    return ActionOutcome(ok: false, note: "\(outcome.note). Inspect the screen and request the tap separately.")
                }
                let result = await executeUnlocked(tap, observation: fresh)
                return ActionOutcome(ok: result.ok, note: "\(outcome.note) -> \(result.note)")
            }
            return outcome
        }

        // 3. HID actions require an active paired session (auto-recover once if dropped while reachable)
        if session == nil && !connecting && reachableDevice != nil {
            _ = await connect()
        }
        guard let session, let frame = latestFrame else {
            return ActionOutcome(ok: false, note: "iPhone control session not connected")
        }
        let w = Double(frame.image.width)
        let h = Double(frame.image.height)
        func pt(_ gx: Int, _ gy: Int) -> TargetPixelPoint {
            let nx = Double(gx.clamped(to: 5...995)) / 1000.0
            let ny = Double(gy.clamped(to: 20...980)) / 1000.0
            return mapNormalizedPoint(nx: nx, ny: ny, frame: frame)
        }
        func resolveCoords(obs: ScreenObservation?) -> (Int, Int)? {
            if cmd.ref == nil && cmd.nums.count == 2 && cmd.nums.allSatisfy({ (0...1000).contains($0) }) {
                return (cmd.nums[0], cmd.nums[1])
            }
            guard let el = obs?.target(cmd) else { return nil }
            return (el.gridX, el.gridY)
        }

        func missingTargetNote(verb: String, obs: ScreenObservation?) -> String {
            if let label = cmd.text, !label.isEmpty {
                let visible = (obs?.elements.prefix(8).map { "\"\($0.label)\"" } ?? []).joined(separator: ", ")
                let hint = visible.isEmpty ? "" : " Visible elements: \(visible)."
                let sourceNote = (obs?.hasNativeUITree == true)
                    ? "no unique enabled match for \"\(label)\" in the UI tree."
                    : "could not find text label \"\(label)\" via OCR (icon-only buttons may lack OCR text)."
                return "\(sourceNote) Inspect the live screenshot and use a listed #N or `\(verb) X Y` on the 0-1000 grid.\(hint)"
            }
            if let ref = cmd.ref {
                return "element #\(ref) not found on the current screen. Inspect the live screenshot and use a valid #N or `\(verb) X Y`."
            }
            return "missing \(verb) target"
        }

        do {
            switch cmd.verb {
            case "tap":
                let tapObs: ScreenObservation?
                if let observation { tapObs = observation }
                else if cmd.ref != nil || (cmd.text != nil && cmd.nums.count < 2) { tapObs = await observe(includeImage: false, annotateSoM: false) }
                else { tapObs = nil }
                guard let (gx, gy) = resolveCoords(obs: tapObs) else {
                    return ActionOutcome(ok: false, note: missingTargetNote(verb: "tap", obs: tapObs))
                }
                try await session.command(.tap(pt(gx, gy)))
                return ActionOutcome(ok: true, note: "tapped \(cmd.text.map { "\"\($0)\" " } ?? "")(\(gx),\(gy))")

            case "double":
                let dblObs: ScreenObservation?
                if let observation { dblObs = observation }
                else if cmd.ref != nil || (cmd.text != nil && cmd.nums.count < 2) { dblObs = await observe(includeImage: false, annotateSoM: false) }
                else { dblObs = nil }
                guard let (gx, gy) = resolveCoords(obs: dblObs) else {
                    return ActionOutcome(ok: false, note: missingTargetNote(verb: "double", obs: dblObs))
                }
                let p = pt(gx, gy)
                try await session.command(.tap(p))
                try? await Task.sleep(for: .milliseconds(70))
                try await session.command(.tap(p))
                return ActionOutcome(ok: true, note: "double-tapped (\(gx),\(gy))")

            case "long":
                let longObs: ScreenObservation?
                if let observation { longObs = observation }
                else if cmd.ref != nil || (cmd.text != nil && cmd.nums.count < 2) { longObs = await observe(includeImage: false, annotateSoM: false) }
                else { longObs = nil }
                guard let (gx, gy) = resolveCoords(obs: longObs) else {
                    return ActionOutcome(ok: false, note: missingTargetNote(verb: "long", obs: longObs))
                }
                let p = pt(gx, gy)
                do {
                    try await session.command(.touch(TouchCommand(contactID: 0, point: p, phase: .began)))
                    try await Task.sleep(for: .milliseconds(650))
                    try await session.command(.touch(TouchCommand(contactID: 0, point: p, phase: .ended)))
                } catch {
                    try? await session.command(.releaseAllInput)
                    throw error
                }
                return ActionOutcome(ok: true, note: "long-pressed (\(gx),\(gy))")

            case "drag":
                let coords: (Int, Int, Int, Int)?
                if let r1 = cmd.ref, let r2 = cmd.ref2,
                   let e1 = observation?.element(r1), let e2 = observation?.element(r2) {
                    coords = (e1.gridX, e1.gridY, e2.gridX, e2.gridY)
                } else if cmd.nums.count >= 4 {
                    coords = (cmd.nums[0], cmd.nums[1], cmd.nums[2], cmd.nums[3])
                } else {
                    coords = nil
                }
                guard let (x1, y1, x2, y2) = coords else { return ActionOutcome(ok: false, note: "missing drag coords") }
                let slip = ScreenPatch.verticalDragDeadzoneAdjustment(
                    fromX: Double(x1) / 1000.0,
                    fromY: Double(y1) / 1000.0,
                    toX: Double(x2) / 1000.0,
                    toY: Double(y2) / 1000.0
                )
                let adjustedY2 = Int((min(max(Double(y2) / 1000.0 + slip, 0.0), 0.999) * 1000.0).rounded())
                try await performSwipe(session: session, from: pt(x1, y1), to: pt(x2, adjustedY2), durationMs: 480, holdStartMs: 220)
                return ActionOutcome(ok: true, note: "dragged (\(x1),\(y1))->(\(x2),\(y2))")

            case "swipe":
                guard cmd.nums.count >= 4 else { return ActionOutcome(ok: false, note: "missing swipe coords") }
                let dur = (cmd.nums.count >= 5 ? cmd.nums[4] : 300).clamped(to: 120...1500)
                try await performSwipe(
                    session: session,
                    from: pt(cmd.nums[0], cmd.nums[1]),
                    to: pt(cmd.nums[2], cmd.nums[3]),
                    durationMs: dur
                )
                return ActionOutcome(ok: true, note: "swiped")

            case "stroke":
                let displayed = frame.metadata.orientation.orientedSize(for: frame.metadata.pixelSize)
                let dw = displayed.width > 0 ? Double(displayed.width) : w
                let dh = displayed.height > 0 ? Double(displayed.height) : h
                guard let plan = StrokeTrajectory.buildPolyline(gridNums: cmd.nums, width: dw, height: dh) else {
                    return ActionOutcome(ok: false, note: "stroke needs at least 2 coordinate pairs")
                }
                try await performDrawing(plan: plan, session: session, frame: frame)
                return ActionOutcome(ok: true, note: "stroked \(cmd.nums.count / 2) pts")

            case "circle":
                guard cmd.nums.count >= 3 else { return ActionOutcome(ok: false, note: "circle needs cx cy r [ry]") }
                let displayed = frame.metadata.orientation.orientedSize(for: frame.metadata.pixelSize)
                let dw = displayed.width > 0 ? Double(displayed.width) : w
                let dh = displayed.height > 0 ? Double(displayed.height) : h
                let ry = cmd.nums.count >= 4 ? cmd.nums[3] : nil
                guard let plan = StrokeTrajectory.buildCircle(
                    cx: cmd.nums[0],
                    cy: cmd.nums[1],
                    rx: cmd.nums[2],
                    ry: ry,
                    width: dw,
                    height: dh
                ) else {
                    return ActionOutcome(ok: false, note: "invalid circle dimensions")
                }
                try await performDrawing(plan: plan, session: session, frame: frame)
                return ActionOutcome(ok: true, note: "drew circle")

            case "scroll":
                let dir = cmd.word ?? "down"
                let (x1, y1, x2, y2): (Int, Int, Int, Int) = switch dir {
                case "down": (500, 740, 500, 260)
                case "up": (500, 260, 500, 740)
                case "left": (820, 500, 180, 500)
                case "right": (180, 500, 820, 500)
                default: (500, 740, 500, 260)
                }
                try await performSwipe(session: session, from: pt(x1, y1), to: pt(x2, y2), durationMs: 320)
                return ActionOutcome(ok: true, note: "scrolled \(dir)")

            case "pinch":
                let cx = cmd.nums.count >= 2 ? cmd.nums[0] : 500
                let cy = cmd.nums.count >= 2 ? cmd.nums[1] : 500
                let zoomOut = (cmd.word ?? "out") == "in"
                try await performPinch(session: session, frame: frame, centerX: cx, centerY: cy, pinchIn: zoomOut)
                return ActionOutcome(ok: true, note: zoomOut ? "pinched in (zoomed out)" : "pinched out (zoomed in)")

            case "type", "replace", "type_enter":
                guard let txt = cmd.text else { return ActionOutcome(ok: false, note: "nothing to type") }
                if let ref = cmd.ref {
                    let refObs: ScreenObservation?
                    if let observation { refObs = observation } else { refObs = await observe(includeImage: false, annotateSoM: false) }
                    guard let el = refObs?.element(ref) else {
                        return ActionOutcome(ok: false, note: "target field #\(ref) not found on current screen; nothing was typed. Tap the field first.")
                    }
                    try await session.command(.tap(pt(el.gridX, el.gridY)))
                    try? await Task.sleep(for: .milliseconds(180))
                } else if let fieldLabel = cmd.word, !fieldLabel.isEmpty {
                    let fieldObs: ScreenObservation?
                    if let observation { fieldObs = observation } else { fieldObs = await observe(includeImage: false, annotateSoM: false) }
                    guard let obs = fieldObs, let el = findElement(named: fieldLabel, in: obs) else {
                        return ActionOutcome(ok: false, note: "target field \"\(fieldLabel)\" not found on screen via OCR; nothing was typed. Tap the field by `tap X Y` first, then run `\(cmd.verb) \"...\"`.")
                    }
                    try await session.command(.tap(pt(el.gridX, el.gridY)))
                    try? await Task.sleep(for: .milliseconds(180))
                }
                if cmd.verb == "replace" {
                    try await sendSpecialKey(session: session, name: "clear")
                    try? await Task.sleep(for: .milliseconds(60))
                }
                try await typeText(session: session, text: txt)
                if cmd.verb == "type_enter" {
                    try? await Task.sleep(for: .milliseconds(120))
                    try await session.command(.keyTap(.return, modifiers: []))
                    return ActionOutcome(ok: true, note: "typed \"\(txt.prefix(40))\" and pressed enter")
                }
                return ActionOutcome(ok: true, note: "\(cmd.verb == "replace" ? "replaced with" : "typed") \"\(txt.prefix(40))\"")

            case "search":
                guard let q = cmd.text, !q.isEmpty else { return ActionOutcome(ok: false, note: "search requires a query") }
                return await performInAppSearch(query: q, observation: observation)

            case "scroll_until":
                guard let target = cmd.text, !target.isEmpty else { return ActionOutcome(ok: false, note: "scroll_until requires target text") }
                return await performScrollUntil(target: target, direction: cmd.word ?? "down", initialObs: observation)

            case "wait_for":
                guard let target = cmd.text, !target.isEmpty else { return ActionOutcome(ok: false, note: "wait_for requires target text") }
                let maxMs = (cmd.nums.first ?? 6000).clamped(to: 500...10000)
                return await performWaitFor(target: target, timeoutMs: maxMs)

            case "hide_keyboard":
                let kbObs: ScreenObservation?
                if let observation {
                    kbObs = observation
                } else {
                    kbObs = await observe(includeImage: false, annotateSoM: false)
                }
                if let obs = kbObs,
                   let doneBtn = obs.elements.first(where: { el in
                       let l = Words.norm(el.label)
                       return el.gridY > 450 && ["done", "hide", "dismiss", "تم", "اخفاء"].contains(l)
                   }) {
                    try await session.command(.tap(pt(doneBtn.gridX, doneBtn.gridY)))
                    return ActionOutcome(ok: true, note: "tapped \"\(doneBtn.label)\" to hide keyboard")
                }
                // Gentle downward drag in middle-lower viewport dismisses interactive iOS keyboards
                try await performSwipe(session: session, from: pt(500, 520), to: pt(500, 820), durationMs: 220)
                return ActionOutcome(ok: true, note: "dismissed keyboard")

            case "enter":
                try await session.command(.keyTap(.return, modifiers: []))
                return ActionOutcome(ok: true, note: "pressed enter")

            case "key":
                let k = (cmd.text ?? "").lowercased()
                try await sendSpecialKey(session: session, name: k)
                return ActionOutcome(ok: true, note: "sent key \(k)")

            case "home":
                try await session.command(.buttonTap(.home))
                activeAppHint = "Home Screen"
                return ActionOutcome(ok: true, note: "pressed Home")

            case "back":
                // Standard iOS edge swipe-back gesture
                try await performSwipe(
                    session: session,
                    from: TargetPixelPoint(x: 0.02 * w, y: 0.50 * h),
                    to: TargetPixelPoint(x: 0.72 * w, y: 0.50 * h),
                    durationMs: 260
                )
                return ActionOutcome(ok: true, note: "swiped back")

            case "recents":
                try await performSwipe(
                    session: session,
                    from: TargetPixelPoint(x: 0.50 * w, y: 0.98 * h),
                    to: TargetPixelPoint(x: 0.50 * w, y: 0.58 * h),
                    durationMs: 380,
                    holdEndMs: 250
                )
                return ActionOutcome(ok: true, note: "opened App Switcher")

            case "spotlight":
                try await performSwipe(session: session, from: pt(500, 350), to: pt(500, 680), durationMs: 240)
                return ActionOutcome(ok: true, note: "opened Spotlight")

            case "notifications":
                try await performSwipe(
                    session: session,
                    from: TargetPixelPoint(x: 0.30 * w, y: 0.02 * h),
                    to: TargetPixelPoint(x: 0.30 * w, y: 0.72 * h),
                    durationMs: 280
                )
                return ActionOutcome(ok: true, note: "opened Notification Center")

            case "quicksettings":
                try await performSwipe(
                    session: session,
                    from: TargetPixelPoint(x: 0.88 * w, y: 0.02 * h),
                    to: TargetPixelPoint(x: 0.88 * w, y: 0.65 * h),
                    durationMs: 280
                )
                return ActionOutcome(ok: true, note: "opened Control Center")

            case "wait":
                let ms = (cmd.nums.first ?? 500).clamped(to: 100...3000)
                try? await Task.sleep(for: .milliseconds(ms))
                return ActionOutcome(ok: true, note: "waited \(ms)ms")

            default:
                return ActionOutcome(ok: false, note: "unsupported verb \(cmd.verb)")
            }
        } catch {
            return ActionOutcome(ok: false, note: "HID error: \(error.localizedDescription)")
        }
    }

    func tapGrid(x: Int, y: Int) async -> ActionOutcome {
        await execute(Cmd(verb: "tap", nums: [x, y], raw: "tap \(x) \(y)"), observation: nil)
    }

    func findElement(named query: String, in obs: ScreenObservation) -> ScreenElement? {
        obs.uniqueTarget(query)
    }

    private func performInAppSearch(query: String, observation: ScreenObservation?) async -> ActionOutcome {
        guard let session, let frame = latestFrame else { return ActionOutcome(ok: false, note: "phone control not connected") }
        let w = Double(frame.image.width), h = Double(frame.image.height)
        let obs: ScreenObservation?
        if let observation {
            obs = observation
        } else {
            obs = await observe(includeImage: false, annotateSoM: false)
        }
        let searchHints = ["search", "find", "بحث", "ابحث", "البحث", "ask meta ai", "explore", "استكشف", "where to", "destination", "الى اين", "وجهه"]
        let searchEl: ScreenElement? = obs.flatMap { current in
            // Native UI Tree exact role match first (works even for localized or icon-only search controls!)
            if let field = current.elements.first(where: { $0.role == "search_field" }) {
                return field
            }
            return current.elements.first(where: { el in
                let l = Words.norm(el.label)
                return searchHints.contains(where: { l == $0 || l.hasPrefix($0 + " ") || l.contains("search") || l.contains("بحث") })
            })
        }
        if let searchEl {
            do {
                let p = TargetPixelPoint(x: Double(searchEl.gridX.clamped(to: 10...990)) / 1000.0 * w,
                                         y: Double(searchEl.gridY.clamped(to: 50...950)) / 1000.0 * h)
                try await session.command(.tap(p))
                markScreenMutated()
                try? await Task.sleep(for: .milliseconds(350))
                // If tapping a Search tab opened a new screen with a search box, tap the top search box too
                if searchEl.gridY > 820, let obs2 = await observe(includeImage: false, annotateSoM: false),
                   let box = obs2.elements.first(where: { el in
                       el.role == "search_field"
                           || (el.gridY < 260 && searchHints.contains(where: { Words.norm(el.label).contains($0) }))
                   }) {
                    try await session.command(.tap(TargetPixelPoint(x: Double(box.gridX) / 1000.0 * w, y: Double(box.gridY) / 1000.0 * h)))
                    try? await Task.sleep(for: .milliseconds(250))
                }
                try await sendSpecialKey(session: session, name: "clear")
                try? await Task.sleep(for: .milliseconds(60))
                try await typeText(session: session, text: query)
                try? await Task.sleep(for: .milliseconds(120))
                try await session.command(.keyTap(.return, modifiers: []))
                return ActionOutcome(ok: true, note: "searched \"\(query)\" in current app")
            } catch {
                return ActionOutcome(ok: false, note: "in-app search failed: \(error.localizedDescription)")
            }
        }
        return ActionOutcome(ok: false, note: "no Search bar found on screen. Look at the live screenshot, tap the search icon with `tap #N` or `tap X Y`, then run `type_enter \"\(query)\"`.")
    }

    private func performScrollUntil(target: String, direction: String, initialObs: ScreenObservation?) async -> ActionOutcome {
        guard let session, let frame = latestFrame else { return ActionOutcome(ok: false, note: "phone control not connected") }
        let w = Double(frame.image.width), h = Double(frame.image.height)
        let startObs: ScreenObservation?
        if let initialObs {
            startObs = initialObs
        } else {
            startObs = await observe(includeImage: false, annotateSoM: false)
        }
        if let obs = startObs,
           let found = findElement(named: target, in: obs) {
            return ActionOutcome(ok: true, note: "\"\(found.label)\" is already visible at #\(found.id) (\(found.gridX),\(found.gridY))")
        }
        let (x1, y1, x2, y2): (Double, Double, Double, Double) = switch direction {
        case "up": (0.5, 0.28, 0.5, 0.74)
        case "left": (0.82, 0.5, 0.18, 0.5)
        case "right": (0.18, 0.5, 0.82, 0.5)
        default: (0.5, 0.74, 0.5, 0.28)
        }
        var lastHash = currentViewportSample()?.visualHash ?? 0
        for step in 1...6 {
            let before = currentViewportSample()
            do {
                try await performSwipe(
                    session: session,
                    from: TargetPixelPoint(x: x1 * w, y: y1 * h),
                    to: TargetPixelPoint(x: x2 * w, y: y2 * h),
                    durationMs: 300
                )
            } catch {
                return ActionOutcome(ok: false, note: "scroll_until swipe error: \(error.localizedDescription)")
            }
            let settled = await waitUntilSettled(before: before, action: .tapOrGesture)
            let curHash = settled?.sample.visualHash ?? 0
            let obs = settled != nil
                ? await observe(frame: settled!.frame, includeImage: false, annotateSoM: false)
                : await observe(includeImage: false, annotateSoM: false)
            if let obs, let found = findElement(named: target, in: obs) {
                return ActionOutcome(ok: true, note: "found \"\(found.label)\" at #\(found.id) (\(found.gridX),\(found.gridY)) after \(step) scroll(s)")
            }
            if curHash != 0 && curHash == lastHash {
                return ActionOutcome(ok: false, note: "reached end of list after \(step) scroll(s); \"\(target)\" not found")
            }
            lastHash = curHash
        }
        return ActionOutcome(ok: false, note: "\"\(target)\" not visible after 6 scrolls \(direction)")
    }

    private func performWaitFor(target: String, timeoutMs: Int) async -> ActionOutcome {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while ContinuousClock.now < deadline {
            if let obs = await observe(includeImage: false, annotateSoM: false),
               let found = findElement(named: target, in: obs) {
                return ActionOutcome(ok: true, note: "\"\(found.label)\" appeared at #\(found.id) (\(found.gridX),\(found.gridY))")
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return ActionOutcome(ok: false, note: "timed out waiting \(timeoutMs)ms for \"\(target)\"")
    }

    /// Pre-warms installed app catalog while the ScreenCaptureKit picker is open so the first launch has 0 lookup latency.
    func warmForSkydive() {
        _ = phonedive_refresh_apps()
    }

    /// Clears `lastTargetBundleID` when the foreground app switches unexpectedly outside a PhoneDive launch.
    func clearLastTargetBundleIfSwitched() {
        lastTargetBundleID = nil
    }

    /// Brings PhoneDive to the foreground when notifications are off and the owner needs to see a question/approval.
    func bringPhoneDiveToFront() async {
        guard UIApplication.shared.applicationState != .active,
              let own = Bundle.main.bundleIdentifier,
              launcher.isAvailable else { return }
        _ = await launcher.launch(bundleID: own)
    }

    /// Silently replaces the paired HID/RSD session on the existing approved tunnel without tearing down
    /// ScreenCaptureKit display sharing or the active WebRTC call.
    func reconnectControlKeepingCapture(keepPNGPaused: Bool = true) async -> Bool {
        guard !connecting, tunnelConnected,
              let nativeSessions, let pairingPersistence, let activeRoute else { return false }
        let shouldPausePNG = keepPNGPaused || nativePNGPaused
        connecting = true
        defer {
            connecting = false
            if shouldPausePNG { setNativePNGPaused(true) }
        }
        let wanted = reachableDevice?.id ?? devices.first?.id
        await detachControlSessionOnly()

        do {
            let outcome = try await DirectLoopbackConnector.connectDiscoveringPort(
                nativeSessions: nativeSessions,
                persistence: pairingPersistence,
                route: activeRoute,
                deviceID: wanted,
                hints: nil,
                allowSweep: true
            )
            discoveredPort = outcome.port
            if shouldPausePNG { setNativePNGPaused(true) }
            let ok = await attachSession(outcome.session, name: outcome.session.device.name, keepCaptureOnFailure: true)
            if ok && shouldPausePNG { setNativePNGPaused(true) }
            return ok
        } catch {
            return false
        }
    }

    /// If the user tapped the Live Activity or switched to PhoneDive to reply/confirm mid-task,
    /// cleanly return to the target app (or Home if none) before continuing.
    func returnToLastTargetAppIfForeground() async {
        guard UIApplication.shared.applicationState == .active else { return }
        if let bundle = lastTargetBundleID,
           bundle != Bundle.main.bundleIdentifier,
           launcher.isAvailable {
            let before = nativePNGPaused ? nil : currentViewportSample()
            let res = await launcher.launch(bundleID: bundle)
            if res.ok && !nativePNGPaused {
                _ = await waitUntilSettled(before: before, action: .appLaunch)
            }
            return
        }
        if nativePNGPaused {
            _ = await performSkydiveGesture(.home)
        }
    }

    private static func teleportBundleID(for verb: String) -> String? {
        switch verb {
        case "appstore", "playstore": return "com.apple.AppStore"
        case "settings": return "com.apple.Preferences"
        case "maps", "navigate": return "com.apple.Maps"
        case "yt": return "com.google.ios.youtube"
        case "whatsapp": return "net.whatsapp.WhatsApp"
        case "sms": return "com.apple.MobileSMS"
        case "mail": return "com.apple.mobilemail"
        case "websearch", "url": return "com.apple.mobilesafari"
        default: return nil
        }
    }

    func openApp(named appName: String) async -> ActionOutcome {
        let installed = launcher.installedApps()
        let searchName = AppCatalog.canonicalSearchName(for: appName)
        if let bundle = AppCatalog.resolveBundleID(for: appName, installedApps: installed)
            ?? AppCatalog.resolveBundleID(for: searchName, installedApps: installed),
           launcher.isAvailable {
            let res = await launcher.launch(bundleID: bundle)
            if res.ok {
                let matchedName = installed.first(where: { $0.bundleID == bundle })?.name ?? searchName
                activeAppHint = matchedName
                if bundle != Bundle.main.bundleIdentifier {
                    lastTargetBundleID = bundle
                }
                markScreenMutated()
                return ActionOutcome(ok: true, note: "opened \"\(matchedName)\" (\(res.note))")
            }
        }
        if !installed.isEmpty {
            let closest = AppCatalog.searchNames(query: appName, installedApps: installed, limit: 6)
            if !closest.isEmpty {
                // If real installed apps are available and none matched closely enough for auto-launch,
                // tell the model the real closest installed app names right away instead of mis-typing in Spotlight!
                return ActionOutcome(
                    ok: false,
                    note: "No exact installed app matched \"\(appName)\". Closest installed apps on this iPhone: \(closest.joined(separator: ", ")). Call `open \"ExactName\"` with the right one."
                )
            }
        }
        // Smart Spotlight search fallback (used only when AppService app list isn't available yet)
        guard let session, let frame = latestFrame else {
            return ActionOutcome(ok: false, note: "Could not open \(searchName) — connect phone control first")
        }
        do {
            try await session.command(.buttonTap(.home))
            try? await Task.sleep(for: .milliseconds(350))
            let w = Double(frame.image.width)
            let h = Double(frame.image.height)
            try await performSwipe(
                session: session,
                from: TargetPixelPoint(x: 0.5 * w, y: 0.38 * h),
                to: TargetPixelPoint(x: 0.5 * w, y: 0.70 * h),
                durationMs: 220
            )
            try? await Task.sleep(for: .milliseconds(380))
            // Always clear any leftover Spotlight query before typing!
            try await sendSpecialKey(session: session, name: "clear")
            try? await Task.sleep(for: .milliseconds(80))
            try await typeText(session: session, text: searchName)
            try? await Task.sleep(for: .milliseconds(550))

            var firstObs = await observe(includeImage: false, annotateSoM: false)
            // Spotlight can keep the old query, and Command-A does not always select it.
            // If the field holds more than the name, delete it key by key and type the name again.
            if let obs = firstObs, let field = obs.elements.first(where: { $0.gridY < 145 && Words.norm($0.label).contains(Words.norm(searchName)) }),
               Words.norm(field.label).count > Words.norm(searchName).count + 2 {
                for _ in 0..<(field.label.count + 8) {
                    try await session.command(.keyTap(.delete, modifiers: []))
                }
                try? await Task.sleep(for: .milliseconds(80))
                try await typeText(session: session, text: searchName)
                try? await Task.sleep(for: .milliseconds(550))
                firstObs = await observe(includeImage: false, annotateSoM: false)
            }

            if let obs = firstObs {
                let normTarget = Words.norm(searchName)
                let pkTarget = AppCatalog.phoneticKey(searchName)
                // Look for an actual app result in the upper half of Spotlight (below search bar y~70..140, above keyboard y~600)
                let resultCandidates = obs.elements.filter { el in
                    el.gridY >= 145 && el.gridY <= 560 && !el.label.trimmingCharacters(in: .whitespaces).isEmpty
                }
                let isWebOnly = { (lbl: String) -> Bool in
                    let l = lbl.lowercased()
                    return l.contains("search web") || l.contains("search app store") || l.contains("بحث في الويب") || l.contains("siri")
                        || l.contains(" - go") || l.contains("http") || l.contains(".com") || l.contains("www.")
                }
                // Tap only an app name: the same text, or the name with at most a few more letters.
                // A web suggestion such as "app store apps for iphone" also contains the name and must not match.
                if let hit = resultCandidates.first(where: { el in
                    guard !isWebOnly(el.label) else { return false }
                    let nl = Words.norm(el.label)
                    guard nl.count >= 2 else { return false }
                    return nl == normTarget
                        || (nl.contains(normTarget) && nl.count <= normTarget.count + 3)
                        || (normTarget.contains(nl) && nl.count * 2 >= normTarget.count)
                        || AppCatalog.phoneticKey(el.label) == pkTarget
                        || (pkTarget.count >= 4 && AppCatalog.editDistance(AppCatalog.phoneticKey(el.label), pkTarget) <= 2)
                }) {
                    try await session.command(.tap(TargetPixelPoint(
                        x: Double(hit.gridX.clamped(to: 10...990)) / 1000.0 * w,
                        y: Double(hit.gridY.clamped(to: 50...950)) / 1000.0 * h
                    )))
                    activeAppHint = hit.label
                    return ActionOutcome(ok: true, note: "opened \"\(hit.label)\" via Spotlight")
                }

                // If the full name had no matching result (possible spelling drift), retry ONCE with a 4-char prefix!
                if searchName.count >= 5 {
                    let prefix = String(searchName.prefix(4))
                    try await sendSpecialKey(session: session, name: "clear")
                    try? await Task.sleep(for: .milliseconds(80))
                    try await typeText(session: session, text: prefix)
                    try? await Task.sleep(for: .milliseconds(500))
                    if let obs2 = await observe(includeImage: false, annotateSoM: false),
                       let hit2 = obs2.elements.first(where: { el in
                           el.gridY >= 145 && el.gridY <= 560 && !isWebOnly(el.label) &&
                           (AppCatalog.editDistance(AppCatalog.phoneticKey(el.label), pkTarget) <= 2
                               || Words.norm(el.label).hasPrefix(Words.norm(prefix)))
                       }) {
                        try await session.command(.tap(TargetPixelPoint(
                            x: Double(hit2.gridX.clamped(to: 10...990)) / 1000.0 * w,
                            y: Double(hit2.gridY.clamped(to: 50...950)) / 1000.0 * h
                        )))
                        activeAppHint = hit2.label
                        return ActionOutcome(ok: true, note: "opened \"\(hit2.label)\" via Spotlight prefix \"\(prefix)\"")
                    }
                    return ActionOutcome(
                        ok: false,
                        note: "Spotlight found no exact app for \"\(searchName)\" (also tried prefix \"\(prefix)\"). Inspect the Spotlight screen below and tap the app directly if visible, or try another spelling."
                    )
                }
            }

            // Last resort when OCR unavailable: press Return on Spotlight Top Hit
            try await session.command(.keyTap(.return, modifiers: []))
            activeAppHint = searchName
            return ActionOutcome(ok: true, note: "submitted \"\(searchName)\" in Spotlight")
        } catch {
            return ActionOutcome(ok: false, note: "Spotlight open failed: \(error.localizedDescription)")
        }
    }

    private func typeText(session: DeviceSession, text: String) async throws {
        let normalized = TypingLayout.plain(text)
        let layout = TypingLayout.current

        // 1. Native HID hardware-layout typing (works across all 115 CLDR layouts including Arabic,
        // with modifier-first sequencing and zero clipboard/paste banners).
        if layout.id != TypingLayout.screen.id,
           phonedive_fast_input_available(),
           let chunks = layout.chunkedStrokes(for: normalized, maxChunkStrokes: 128) {
            for (idx, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                guard isReady else { throw CancellationError() }
                let ok = await NativeFastInput.typeLayout(chunk, interKeyMs: 8)
                if !ok {
                    try Task.checkCancellation()
                    // Never fall back to re-type or paste after chunk 0 already entered text.
                    if idx > 0 { throw CancellationError() }
                    break
                }
                if idx + 1 < chunks.count {
                    try? await Task.sleep(for: .milliseconds(24))
                } else {
                    return
                }
            }
        }

        // 2. US-QWERTY ASCII HID fallback ONLY when US English layout is selected.
        // Never send US-QWERTY HID usages to a non-US layout (e.g., Arabic/AZERTY) — use clipboard paste instead.
        let isPureASCII = normalized.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.value >= 32 && $0.value <= 126 || $0.value == 10 || $0.value == 9)
        }
        if isPureASCII && layout.id == TypingLayout.defaultID {
            if phonedive_fast_input_available(), await NativeFastInput.typeASCII(normalized, interKeyMs: 8) {
                return
            }
            for ch in normalized {
                try Task.checkCancellation()
                guard isReady else { throw CancellationError() }
                if ch == " " {
                    try await session.command(.keyTap(.space, modifiers: []))
                } else if ch == "\n" {
                    try await session.command(.keyTap(.return, modifiers: []))
                } else if ch == "\t" {
                    try await session.command(.keyTap(.tab, modifiers: []))
                } else {
                    try await session.command(.keyTap(.character(ch), modifiers: []))
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        } else {
            // 3. Emoji / other-script fallback: snapshot user's clipboard, paste via Cmd+V, and restore asynchronously.
            let previousClipboard = UIPasteboard.general.string
            let beforeSample = currentViewportSample()
            UIPasteboard.general.string = normalized
            try? await Task.sleep(for: .milliseconds(55))
            try await session.command(.keyTap(.character("v"), modifiers: [.command]))
            // Fast visual check: only run full Vision OCR for iOS's "Allow Paste" alert if the screen actually dimmed/changed.
            try? await Task.sleep(for: .milliseconds(150))
            let afterSample = currentViewportSample()
            let mightHavePasteAlert: Bool = {
                guard let b = beforeSample, let a = afterSample else { return true }
                let diff = ViewportDiff.between(b, a)
                return diff.meanL1 > 0.035 || diff.activeTileFraction > 0.12
            }()
            if mightHavePasteAlert,
               let obs = await observe(includeImage: false, annotateSoM: false),
               obs.elements.contains(where: {
                   let t = $0.label.lowercased()
                   return t.contains("would like to paste") || t.contains("يريد اللصق") || t.contains("اللصق من")
               }),
               let allowBtn = obs.elements.first(where: {
                   let t = $0.label.trimmingCharacters(in: .whitespaces).lowercased()
                   return ["allow paste", "allow", "السماح باللصق", "سماح"].contains(t)
               }),
               let frame = latestFrame {
                let w = Double(frame.image.width)
                let h = Double(frame.image.height)
                try await session.command(.tap(TargetPixelPoint(
                    x: Double(allowBtn.gridX.clamped(to: 5...995)) / 1000.0 * w,
                    y: Double(allowBtn.gridY.clamped(to: 45...975)) / 1000.0 * h
                )))
                try? await Task.sleep(for: .milliseconds(140))
            }
            if let previousClipboard, previousClipboard != normalized {
                let pasted = normalized
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(650))
                    if UIPasteboard.general.string == pasted {
                        UIPasteboard.general.string = previousClipboard
                    }
                }
            }
        }
    }

    private func sendSpecialKey(session: DeviceSession, name: String) async throws {
        switch name {
        case "backspace", "delete": try await session.command(.keyTap(.delete, modifiers: []))
        case "clear", "clear_all":
            try await session.command(.keyTap(.character("a"), modifiers: [.command]))
            try? await Task.sleep(for: .milliseconds(45))
            try await session.command(.keyTap(.delete, modifiers: []))
        case "enter", "return", "search", "go": try await session.command(.keyTap(.return, modifiers: []))
        case "tab": try await session.command(.keyTap(.tab, modifiers: []))
        case "escape", "esc": try await session.command(.keyTap(.escape, modifiers: []))
        case "select_all": try await session.command(.keyTap(.character("a"), modifiers: [.command]))
        case "copy": try await session.command(.keyTap(.character("c"), modifiers: [.command]))
        case "paste": try await session.command(.keyTap(.character("v"), modifiers: [.command]))
        case "undo": try await session.command(.keyTap(.character("z"), modifiers: [.command]))
        case "up": try await session.command(.keyTap(.upArrow, modifiers: []))
        case "down": try await session.command(.keyTap(.downArrow, modifiers: []))
        case "left": try await session.command(.keyTap(.leftArrow, modifiers: []))
        case "right": try await session.command(.keyTap(.rightArrow, modifiers: []))
        default: break
        }
    }

    /// Maps normalized display coordinates `(0...1, 0...1)` to native digitizer pixels,
    /// handling both portrait and landscape orientations via `RemoteCoordinateMapper`.
    private func mapNormalizedPoint(nx: Double, ny: Double, frame: RemoteDisplayFrame) -> TargetPixelPoint {
        let native = frame.metadata.pixelSize
        let orientation = frame.metadata.orientation
        let displayed = orientation.orientedSize(for: native)
        if displayed.width > 0 && displayed.height > 0 && native.width > 0 && native.height > 0 {
            let dw = Double(displayed.width)
            let dh = Double(displayed.height)
            let viewport = Viewport(origin: Point2D(x: 0, y: 0), size: Size2D(width: dw, height: dh))
            if let mapped = RemoteCoordinateMapper.mapInitialTouch(
                Point2D(x: nx * dw, y: ny * dh),
                in: viewport,
                targetPixels: native,
                orientation: orientation
            ) {
                return mapped
            }
        }
        return TargetPixelPoint(x: nx * Double(frame.image.width), y: ny * Double(frame.image.height))
    }

    /// Sends a verified single tap at a normalized screen coordinate `(0...1, 0...1)` for self-testing.
    func performSelfTestTap(normalizedX: Double, normalizedY: Double) async -> Bool {
        await withHIDLock {
            guard let session = self.session, let frame = self.latestFrame else { return false }
            let target = self.mapNormalizedPoint(
                nx: max(0.05, min(0.95, normalizedX)),
                ny: max(0.08, min(0.92, normalizedY)),
                frame: frame
            )
            do {
                try await session.command(.tap(target))
                return true
            } catch {
                return false
            }
        }
    }

    /// Pauses or resumes the native PNG screenshot loop (used during ScreenCaptureKit sharing).
    func setNativePNGPaused(_ paused: Bool) {
        nativePNGPaused = paused
        if phonedive_fast_input_available() {
            phonedive_set_png_paused(paused)
        }
    }

    /// Executes a normalized gesture translated from OpenAI Skydive's desktop command stream.
    func performSkydiveGesture(_ gesture: SkydiveGesture) async -> Bool {
        if case .open(let appName) = gesture {
            let outcome = await openApp(named: appName)
            return outcome.ok
        }
        return await withHIDLock {
            guard let session = self.session else { return false }
            let frame = self.latestFrame
            let fallbackBounds: CGRect = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.nativeBounds
                ?? CGRect(x: 0, y: 0, width: 1179, height: 2556)
            @MainActor func mapped(_ nx: Double, _ ny: Double) -> TargetPixelPoint {
                if let frame {
                    return self.mapNormalizedPoint(nx: nx, ny: ny, frame: frame)
                }
                return TargetPixelPoint(x: nx * Double(fallbackBounds.width), y: ny * Double(fallbackBounds.height))
            }
            do {
                switch gesture {
                case let .hold(x, y, seconds):
                    let target = mapped(x, y)
                    do {
                        try await session.command(.touch(TouchCommand(contactID: 0, point: target, phase: .began)))
                        try await Task.sleep(for: .seconds(seconds))
                        try await session.command(.touch(TouchCommand(contactID: 0, point: target, phase: .ended)))
                    } catch {
                        try? await session.command(.releaseAllInput)
                        throw error
                    }
                    self.markScreenMutated()
                    return true
                case let .tap(x, y):
                    try await session.command(.tap(mapped(x, y)))
                    self.markScreenMutated()
                    return true
                case let .drag(x1, y1, x2, y2, dur):
                    let ms = max(120, min(650, Int((dur * 1000).rounded())))
                    let slip = ScreenPatch.verticalDragDeadzoneAdjustment(fromX: x1, fromY: y1, toX: x2, toY: y2)
                    let adjustedY2 = min(max(y2 + slip, 0.0), 0.999)
                    try await self.performSwipe(
                        session: session,
                        from: mapped(x1, y1),
                        to: mapped(x2, adjustedY2),
                        durationMs: ms,
                        holdEndMs: 64
                    )
                    self.markScreenMutated()
                    return true
                case .text(let s):
                    try await self.typeText(session: session, text: s)
                    self.markScreenMutated()
                    return true
                case .enter:
                    try await session.command(.keyTap(.return, modifiers: []))
                    self.markScreenMutated()
                    return true
                case .erase:
                    try await session.command(.keyTap(.delete, modifiers: []))
                    self.markScreenMutated()
                    return true
                case .home:
                    try await session.command(.buttonTap(.home))
                    self.activeAppHint = "Home Screen"
                    self.markScreenMutated()
                    return true
                case .spotlight:
                    if phonedive_fast_input_available(), await NativeFastInput.performShortcut(1) {
                        self.markScreenMutated()
                        return true
                    }
                    try await self.performSwipe(
                        session: session,
                        from: mapped(0.5, 0.35),
                        to: mapped(0.5, 0.68),
                        durationMs: 220
                    )
                    self.markScreenMutated()
                    return true
                case .switcher:
                    if phonedive_fast_input_available(), await NativeFastInput.performShortcut(2) {
                        self.markScreenMutated()
                        return true
                    }
                    try await self.performSwipe(
                        session: session,
                        from: mapped(0.5, 0.98),
                        to: mapped(0.5, 0.58),
                        durationMs: 360,
                        holdEndMs: 220
                    )
                    self.markScreenMutated()
                    return true
                case .open:
                    return false
                }
            } catch {
                return false
            }
        }
    }

    private func performPinch(
        session: DeviceSession,
        frame: RemoteDisplayFrame,
        centerX: Int,
        centerY: Int,
        pinchIn: Bool
    ) async throws {
        let cx = Double(centerX.clamped(to: 200...800)) / 1000.0
        let cy = Double(centerY.clamped(to: 220...780)) / 1000.0
        let startSpread = pinchIn ? 0.20 : 0.05
        let endSpread = pinchIn ? 0.05 : 0.20
        let steps = 12
        do {
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let spread = startSpread + (endSpread - startSpread) * t
                let p1 = mapNormalizedPoint(nx: max(0.05, cx - spread), ny: cy, frame: frame)
                let p2 = mapNormalizedPoint(nx: min(0.95, cx + spread), ny: cy, frame: frame)
                let phase: TouchPhase = i == 0 ? .began : (i == steps ? .ended : .moved)
                try await session.command(.touch(TouchCommand(contactID: 0, point: p1, phase: phase)))
                try await session.command(.touch(TouchCommand(contactID: 1, point: p2, phase: phase)))
                if i < steps {
                    try await Task.sleep(for: .milliseconds(18))
                }
            }
        } catch {
            try? await session.command(.releaseAllInput)
            throw error
        }
    }

    private func performSwipe(
        session: DeviceSession,
        from: TargetPixelPoint,
        to: TargetPixelPoint,
        durationMs: Int,
        holdStartMs: Int = 0,
        holdEndMs: Int = 0
    ) async throws {
        let waypoints = ScrollTrajectory.build(
            fromX: from.x,
            fromY: from.y,
            toX: to.x,
            toY: to.y,
            durationMs: durationMs,
            holdEndMs: holdEndMs
        )
        // Execute the complete swipe/drag gesture in a single native Rust FFI call (Action #19).
        if phonedive_fast_input_available() {
            var xs = [from.x]
            var ys = [from.y]
            var ds: [UInt32] = [0]
            for wp in waypoints {
                xs.append(wp.x)
                ys.append(wp.y)
                ds.append(UInt32(max(0, wp.delayMs)))
            }
            if await NativeFastInput.performTouchPath(xs: xs, ys: ys, delaysMs: ds, holdStartMs: UInt32(max(0, holdStartMs))) {
                return
            }
        }
        do {
            try await session.command(.touch(TouchCommand(contactID: 0, point: from, phase: .began)))
            if holdStartMs > 0 { try await Task.sleep(for: .milliseconds(holdStartMs)) }
            for wp in waypoints {
                try await session.command(.touch(TouchCommand(
                    contactID: 0,
                    point: TargetPixelPoint(x: wp.x, y: wp.y),
                    phase: .moved
                )))
                if wp.delayMs > 0 {
                    try await Task.sleep(for: .milliseconds(wp.delayMs))
                }
            }
            try await session.command(.touch(TouchCommand(contactID: 0, point: to, phase: .ended)))
        } catch {
            // Never leave a finger stuck down if the gesture fails or is cancelled mid-flight.
            try? await session.command(.releaseAllInput)
            throw error
        }
    }

    /// Streams a smooth continuous finger-drawing stroke over HID touch events
    /// with clean pen-down settle and pen-up lift gap so PencilKit / Freeform / Notes strokes never bridge.
    private func performDrawing(
        plan: StrokeTrajectory.Plan,
        session: DeviceSession,
        frame: RemoteDisplayFrame
    ) async throws {
        guard let first = plan.points.first, let last = plan.points.last else { return }
        let startPt = mapNormalizedPoint(nx: first.nx, ny: first.ny, frame: frame)
        let endPt = mapNormalizedPoint(nx: last.nx, ny: last.ny, frame: frame)
        if phonedive_fast_input_available() {
            var xs: [Double] = []
            var ys: [Double] = []
            var ds: [UInt32] = []
            xs.reserveCapacity(plan.points.count)
            ys.reserveCapacity(plan.points.count)
            ds.reserveCapacity(plan.points.count)
            for (idx, p) in plan.points.enumerated() {
                let mapped = mapNormalizedPoint(nx: p.nx, ny: p.ny, frame: frame)
                xs.append(mapped.x)
                ys.append(mapped.y)
                let delayMs = idx == 0 ? 0 : (idx == plan.points.count - 1 ? 14 : plan.stepDelayMs)
                ds.append(UInt32(max(0, delayMs)))
            }
            if await NativeFastInput.performTouchPath(xs: xs, ys: ys, delaysMs: ds, holdStartMs: 22) {
                try? await Task.sleep(for: .milliseconds(40))
                return
            }
        }
        do {
            try await session.command(.touch(TouchCommand(contactID: 0, point: startPt, phase: .began)))
            try await Task.sleep(for: .milliseconds(22))
            for idx in 1..<plan.points.count {
                let p = plan.points[idx]
                let mapped = mapNormalizedPoint(nx: p.nx, ny: p.ny, frame: frame)
                try await session.command(.touch(TouchCommand(contactID: 0, point: mapped, phase: .moved)))
                let delayMs = idx == plan.points.count - 1 ? 14 : plan.stepDelayMs
                if delayMs > 0 {
                    try await Task.sleep(for: .milliseconds(delayMs))
                }
            }
            try await session.command(.touch(TouchCommand(contactID: 0, point: endPt, phase: .ended)))
            try await Task.sleep(for: .milliseconds(40))
        } catch {
            try? await session.command(.releaseAllInput)
            throw error
        }
    }

    private func beginBackgroundLease() {
        guard bgTaskID == .invalid else { return }
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "PhoneDiveSession") { [weak self] in
            self?.endBackgroundLease()
        }
    }

    private func endBackgroundLease() {
        guard bgTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTaskID)
        bgTaskID = .invalid
    }
}

/// Async Swift bridge for single-call native Rust typing & touch-path execution (`fast-input.rs`).
private enum NativeFastInput {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var continuations: [UInt64: CheckedContinuation<Bool, Never>] = [:]

    private static let cCallback: PhoneDiveFastCallback = { id, ok in
        lock.lock()
        let cont = continuations.removeValue(forKey: id)
        lock.unlock()
        cont?.resume(returning: ok)
    }

    static func typeASCII(_ text: String, interKeyMs: UInt32 = 8) async -> Bool {
        await runCancellable {
            text.withCString { ptr in
                phonedive_type_ascii(ptr, interKeyMs, cCallback)
            }
        }
    }

    static func typeLayout(_ words: [UInt16], interKeyMs: UInt32 = 8) async -> Bool {
        guard !words.isEmpty else { return false }
        return await runCancellable {
            words.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return 0 }
                return phonedive_type_layout(base, buf.count, interKeyMs, cCallback)
            }
        }
    }

    static func performShortcut(_ kind: UInt8) async -> Bool {
        await runCancellable {
            phonedive_perform_shortcut(kind, cCallback)
        }
    }

    static func performTouchPath(xs: [Double], ys: [Double], delaysMs: [UInt32], holdStartMs: UInt32) async -> Bool {
        guard xs.count == ys.count, xs.count == delaysMs.count, xs.count >= 2 else { return false }
        return await runCancellable {
            xs.withUnsafeBufferPointer { xb in
                ys.withUnsafeBufferPointer { yb in
                    delaysMs.withUnsafeBufferPointer { db in
                        guard let xp = xb.baseAddress, let yp = yb.baseAddress, let dp = db.baseAddress else { return 0 }
                        return phonedive_perform_touch_path(xp, yp, dp, xs.count, holdStartMs, cCallback)
                    }
                }
            }
        }
    }

    private static func runCancellable(_ enqueue: @escaping @Sendable () -> UInt64) async -> Bool {
        final class Box: @unchecked Sendable {
            var opID: UInt64 = 0
        }
        let box = Box()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                lock.lock()
                let id = enqueue()
                if id == 0 {
                    lock.unlock()
                    cont.resume(returning: false)
                    return
                }
                box.opID = id
                continuations[id] = cont
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let id = box.opID
            lock.unlock()
            if id != 0 { phonedive_cancel_fast_op(id) }
        }
    }
}
