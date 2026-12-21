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

/// Owns the embedded loopback VPN tunnel (`CellUseTunnel`), one-time Developer Mode pairing,
/// `DeviceHubClient` session, live `RemoteDisplayFrame` stream, and HID + AppService execution.
@MainActor
@Observable
final class PhoneController {
    let tunnel = CellUseTunnelController(
        providerBundleIdentifier: (Bundle.main.bundleIdentifier ?? "app.phonedive") + ".tunnel"
    )
    let launcher = PairedLauncher()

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
    private(set) var lastError: String?
    /// Stored copy of the tunnel status, so SwiftUI updates when it changes.
    private(set) var tunnelStatus: NEVPNStatus = .invalid
    /// True when iOS has no VPN profile for PhoneDive. The next tunnel start then shows the system question.
    private(set) var tunnelProfileMissing = false
    private(set) var tunnelBusy = false
    /// A pairing error for the user, in plain words.
    private(set) var pairingError: String?
    private(set) var justPaired: DeviceSummary?
    private(set) var lastTransportMode: String = ""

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
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private var routeDiagnostics: RouteDiagnostics?
    @ObservationIgnored private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var lastDeviceIDKey = "phonedive.lastDeviceID"
    @ObservationIgnored private var vpnObserver: NSObjectProtocol?

    var tunnelConnected: Bool { tunnelStatus == .connected }
    var tunnelText: String {
        switch tunnelStatus {
        case .connected: L10n.t("tunnel.connected")
        case .connecting, .reasserting: L10n.t("tunnel.connecting")
        case .disconnecting: L10n.t("tunnel.stopping")
        case .disconnected: L10n.t("tunnel.off")
        case .invalid: L10n.t("tunnel.not_set_up")
        @unknown default: L10n.t("tunnel.unknown")
        }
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
    var isReady: Bool { hasSession && inputReady && latestFrame != nil }
    var reachableDevice: DeviceSummary? {
        if let saved = UserDefaults.standard.string(forKey: lastDeviceIDKey),
           let match = devices.first(where: { $0.id.rawValue == saved && $0.reachability == .reachable }) {
            return match
        }
        return devices.first(where: { $0.reachability == .reachable }) ?? devices.first
    }

    func prepare(useEmbeddedTunnel: Bool = true, peerIP: String = "10.7.0.1") async {
        if useEmbeddedTunnel {
            // Without a saved profile, iOS shows the VPN question. The setup explains it first,
            // so do not start the tunnel at launch in that case.
            let saved = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
            tunnelProfileMissing = saved.isEmpty
            if !tunnelProfileMissing { await ensureTunnelUp() }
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
            if !devices.isEmpty && !tunnelProfileMissing { startDiscovery() }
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
        guard tunnel.status != .connected else { return }
        tunnelBusy = true
        defer { tunnelBusy = false; refreshTunnelStatus() }
        statusMessage = L10n.t("ctrl.tunnel_starting")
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
            }
        } catch {
            lastError = error.localizedDescription
            statusMessage = L10n.f("ctrl.tunnel_error", error.localizedDescription)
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
        justPaired = nil
        lastError = nil
        statusMessage = L10n.t("ctrl.preparing_code")
        beginBackgroundLease()
        // iOS suspends a background app after about 30 s. The user needs more time in Settings.
        BackgroundKeepAlive.shared.acquire("pairing")

        pairingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.pairing = false
                self.pairingCode = nil
                self.endBackgroundLease()
                BackgroundKeepAlive.shared.release("pairing")
            }
            await self.prepare()
            self.startDiscovery()
            guard self.initialized, let client = self.client, !Task.isCancelled else {
                self.pairingError = L10n.t("pair.start_failed")
                return
            }
            do {
                let authCenter = UNUserNotificationCenter.current()
                _ = try? await authCenter.requestAuthorization(options: [.alert, .sound])
                for try await event in client.pair(PairingRequest()) {
                    guard !Task.isCancelled else { return }
                    switch event {
                    case .advertising:
                        self.advertising = true
                        self.statusMessage = L10n.t("pair.advertising")
                    case .waitingForCodeEntry(let code):
                        let repeated = self.pairingCode == code.displayValue
                        self.pairingCode = code.displayValue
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
                        self.statusMessage = L10n.t("pair.saving")
                        authCenter.removeDeliveredNotifications(withIdentifiers: ["phonedive.pair"])
                    case .paired(let device):
                        if !self.devices.contains(where: { $0.id == device.id }) {
                            self.devices.append(device)
                        }
                        UserDefaults.standard.set(device.id.rawValue, forKey: self.lastDeviceIDKey)
                        self.justPaired = device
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
                    self.statusMessage = self.pairingError ?? L10n.t("pair.failed")
                }
            }
        }
    }

    static func friendlyConnectError(_ error: Error) -> String {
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
        BackgroundKeepAlive.shared.release("pairing")
    }

    func forgetAllPairings() async {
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
        if hasSession { return true }
        guard initialized, let client else {
            lastError = L10n.t("ctrl.not_initialized")
            return false
        }
        guard !connecting else { return false }
        connecting = true
        lastError = nil
        BackgroundKeepAlive.shared.acquire("connect")
        defer { BackgroundKeepAlive.shared.release("connect") }
        await ensureTunnelUp()
        // Discovery ends when the tunnel or the network changes. Start it again if it stopped.
        startDiscovery()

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

        // Fast Path 1: Direct local loopback (`10.7.0.1:49152`) without waiting 25s for Wi-Fi mDNS / Bonjour.
        // Uses the exact same cryptographic Pair Verify + TLS-PSK + CoreDevice RSD stack.
        if let nativeSessions, let pairingPersistence, let activeRoute, tunnelConnected, reachable() == nil {
            statusMessage = L10n.t("ctrl.connecting_direct")
            beginBackgroundLease()
            do {
                let directSession = try await DirectLoopbackConnector.connect(
                    nativeSessions: nativeSessions,
                    persistence: pairingPersistence,
                    route: activeRoute,
                    deviceID: wanted
                )
                lastTransportMode = "loopback"
                return await attachSession(directSession, name: directSession.device.name)
            } catch {
                NSLog("PhoneDive: direct loopback connect failed (\(error)), falling back to Bonjour")
            }
        }

        // Fast Path 2 / Fallback: Bonjour discovery (bounded to 6s instead of 25s).
        statusMessage = L10n.t("ctrl.looking")
        let findDeadline = ContinuousClock.now.advanced(by: .seconds(6))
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
                return await attachSession(newSession, name: target.name)
            } catch {
                connecting = false
                lastError = Self.friendlyConnectError(error)
                statusMessage = lastError!
                endBackgroundLease()
                return false
            }
        }

        // Final direct loopback retry once tunnel routes settle.
        if let nativeSessions, let pairingPersistence, let activeRoute, tunnelConnected {
            beginBackgroundLease()
            do {
                let directSession = try await DirectLoopbackConnector.connect(
                    nativeSessions: nativeSessions,
                    persistence: pairingPersistence,
                    route: activeRoute,
                    deviceID: wanted
                )
                lastTransportMode = "loopback"
                return await attachSession(directSession, name: directSession.device.name)
            } catch {
                connecting = false
                lastError = Self.friendlyConnectError(error)
                statusMessage = lastError!
                endBackgroundLease()
                return false
            }
        }

        connecting = false
        lastError = L10n.t("ctrl.unreachable")
        statusMessage = lastError!
        return false
    }

    private func attachSession(_ newSession: DeviceSession, name: String) async -> Bool {
        session = newSession
        UserDefaults.standard.set(newSession.device.id.rawValue, forKey: lastDeviceIDKey)
        connecting = false
        statusMessage = L10n.f("ctrl.connected_to", name)

        framesTask = Task { [weak self] in
            for await frame in newSession.frames {
                guard let self, !Task.isCancelled else { break }
                self.latestFrame = frame
                self.receivedFrames += 1
                for waiter in self.frameWaiters.values {
                    waiter(frame)
                }
                self.onNewFrame?(frame)
            }
        }

        eventsTask = Task { [weak self] in
            do {
                for try await update in newSession.events {
                    guard let self, !Task.isCancelled else { break }
                    self.handleSessionUpdate(update)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.lastError = error.localizedDescription
                self.statusMessage = L10n.f("ctrl.session_ended", error.localizedDescription)
                await self.disconnect()
            }
        }

        // Wait up to 4 seconds for first frame + inputReady
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline && (!inputReady || latestFrame == nil) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    private func handleSessionUpdate(_ update: SessionUpdate) {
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

    func disconnect() async {
        launcher.cancel()
        eventsTask?.cancel(); eventsTask = nil
        framesTask?.cancel(); framesTask = nil
        if let s = session {
            session = nil
            await s.disconnect()
        }
        inputReady = false
        connecting = false
        endBackgroundLease()
    }

    // MARK: - Observation

    func observe(includeImage: Bool = true, maxDim: CGFloat = 960, quality: CGFloat = 0.78, annotateSoM: Bool = true) async -> ScreenObservation? {
        guard let frame = latestFrame else { return nil }
        return await VisionEngine.analyze(
            cgImage: frame.image,
            appHint: activeAppHint,
            includeImage: includeImage,
            maxDim: maxDim,
            quality: quality,
            annotateSoM: annotateSoM
        )
    }

    func observe(frame: RemoteDisplayFrame, includeImage: Bool = false, maxDim: CGFloat = 960, quality: CGFloat = 0.78, annotateSoM: Bool = false) async -> ScreenObservation {
        await VisionEngine.analyze(
            cgImage: frame.image,
            appHint: activeAppHint,
            includeImage: includeImage,
            maxDim: maxDim,
            quality: quality,
            annotateSoM: annotateSoM
        )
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
        if let initialSample = ViewportSample.from(currentFrame.image) {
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

    func waitForFreshFrame(timeoutMs: Int = 1100) async {
        let startCount = receivedFrames
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while ContinuousClock.now < deadline {
            if receivedFrames > startCount {
                try? await Task.sleep(for: .milliseconds(160))
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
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
        await withHIDLock {
            await self.executeUnlocked(cmd, observation: observation)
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
            // Do not silently drop `msg`: wait for search results, open the matching contact row, and type draft without sending.
            let resultsSettled = await waitUntilSettled(before: currentViewportSample(), action: .tapOrGesture)
            let resultsObs = resultsSettled != nil
                ? await observe(frame: resultsSettled!.frame, includeImage: false, annotateSoM: false)
                : await observe(includeImage: false, annotateSoM: false)
            let normTarget = Words.norm(target)
            if let resultsObs,
               let row = resultsObs.elements.first(where: { el in
                   el.gridY > 190 && el.gridY < 750 && {
                       let l = Words.norm(el.label)
                       return l == normTarget || l.hasPrefix(normTarget) || (normTarget.count >= 3 && l.contains(normTarget))
                   }()
               }) {
                let tapOut = await executeUnlocked(Cmd(verb: "tap", nums: [row.gridX, row.gridY], raw: "tap \(row.gridX) \(row.gridY)"), observation: nil)
                if tapOut.ok {
                    let chatSettled = await waitUntilSettled(before: currentViewportSample(), action: .tapOrGesture)
                    let chatObs = chatSettled != nil
                        ? await observe(frame: chatSettled!.frame, includeImage: false, annotateSoM: false)
                        : await observe(includeImage: false, annotateSoM: false)
                    if let chatObs,
                       let compose = chatObs.elements.first(where: { el in
                           let l = Words.norm(el.label)
                           return el.gridY > 750 && (l.contains("message") || l.contains("رساله") || l.contains("اكتب"))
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
            }
            return ActionOutcome(ok: false, note: "searched WhatsApp for \"\(target)\", but message \"\(msg.prefix(40))\" was NOT typed yet — tap the matching contact on screen, then type the message")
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
            if res.ok { activeAppHint = cmd.text ?? cmd.verb }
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
                if let fresh {
                    let normTab = Words.norm(targetTab)
                    if let el = fresh.elements.first(where: {
                        let nl = Words.norm($0.label)
                        return nl == normTab || nl.contains(normTab) || (nl.count >= 3 && normTab.contains(nl))
                    }) {
                        let tapOut = await executeUnlocked(
                            Cmd(verb: "tap", nums: [el.gridX, el.gridY], raw: "tap \(el.gridX) \(el.gridY)"),
                            observation: nil
                        )
                        return ActionOutcome(ok: tapOut.ok, note: "\(outcome.note) -> tapped \"\(el.label)\"")
                    }
                }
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
            let ny = Double(gy.clamped(to: 45...975)) / 1000.0
            return TargetPixelPoint(x: nx * w, y: ny * h)
        }
        func resolveCoords(label: String? = cmd.text, obs: ScreenObservation?) -> (Int, Int)? {
            if let ref = cmd.ref, let el = obs?.element(ref) { return (el.gridX, el.gridY) }
            if cmd.nums.count >= 2 { return (cmd.nums[0], cmd.nums[1]) }
            if let label, !label.isEmpty, let obs, let el = findElement(named: label, in: obs) {
                return (el.gridX, el.gridY)
            }
            return nil
        }

        func missingTargetNote(verb: String, obs: ScreenObservation?) -> String {
            if let label = cmd.text, !label.isEmpty {
                let visible = (obs?.elements.prefix(8).map { "\"\($0.label)\"" } ?? []).joined(separator: ", ")
                let hint = visible.isEmpty ? "" : " Visible text: \(visible)."
                return "could not find text label \"\(label)\" via OCR (icon-only buttons have no text). Inspect the live screenshot and use `\(verb) X Y` on the 0-1000 grid.\(hint)"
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
                try await session.command(.touch(TouchCommand(contactID: 0, point: p, phase: .began)))
                try? await Task.sleep(for: .milliseconds(650))
                try await session.command(.touch(TouchCommand(contactID: 0, point: p, phase: .ended)))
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
                try await performSwipe(session: session, from: pt(x1, y1), to: pt(x2, y2), durationMs: 480, holdStartMs: 220)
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
        let rawQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQ.isEmpty else { return nil }
        // Raw exact match first so symbol/operator keys ("+", "=", "×", "÷", "-") are not stripped by Words.norm!
        if let rawExact = obs.elements.first(where: { $0.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(rawQ) == .orderedSame }) {
            return rawExact
        }
        let q = Words.norm(rawQ)
        guard !q.isEmpty else { return nil }
        if let exact = obs.elements.first(where: { Words.norm($0.label) == q }) { return exact }
        if let starts = obs.elements.first(where: { Words.norm($0.label).hasPrefix(q) }) { return starts }
        if q.count >= 2, let contains = obs.elements.first(where: { Words.norm($0.label).contains(q) }) { return contains }
        let pq = AppCatalog.phoneticKey(q)
        if pq.count >= 4 {
            let maxDist = pq.count >= 7 ? 2 : 1
            return obs.elements.first(where: { el in
                let pe = AppCatalog.phoneticKey(el.label)
                return pe.count >= 4 && AppCatalog.editDistance(pq, pe) <= maxDist
            })
        }
        return nil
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
        if let obs, let searchEl = obs.elements.first(where: { el in
            let l = Words.norm(el.label)
            return searchHints.contains(where: { l == $0 || l.hasPrefix($0 + " ") || l.contains("search") || l.contains("بحث") })
        }) {
            do {
                let p = TargetPixelPoint(x: Double(searchEl.gridX.clamped(to: 10...990)) / 1000.0 * w,
                                         y: Double(searchEl.gridY.clamped(to: 50...950)) / 1000.0 * h)
                try await session.command(.tap(p))
                try? await Task.sleep(for: .milliseconds(350))
                // If tapping a Search tab opened a new screen with a search box, tap the top search box too
                if searchEl.gridY > 820, let obs2 = await observe(includeImage: false, annotateSoM: false),
                   let box = obs2.elements.first(where: { el in
                       el.gridY < 260 && searchHints.contains(where: { Words.norm(el.label).contains($0) })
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
        return ActionOutcome(ok: false, note: "no text-labeled Search bar found on screen (icon-only magnifying-glass buttons are invisible to OCR). Look at the live screenshot, tap the search icon with `tap X Y`, then run `type_enter \"\(query)\"`.")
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
        let isPureASCII = text.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 32 && $0.value <= 126 }
        if isPureASCII {
            for ch in text {
                if ch == " " {
                    try await session.command(.keyTap(.space, modifiers: []))
                } else {
                    try await session.command(.keyTap(.character(ch), modifiers: []))
                }
                try? await Task.sleep(for: .milliseconds(22))
            }
        } else {
            // Arabic / Emoji / Unicode: snapshot user's clipboard, paste via Cmd+V, and restore asynchronously!
            let previousClipboard = UIPasteboard.general.string
            let beforeSample = currentViewportSample()
            UIPasteboard.general.string = text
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
            if let previousClipboard, previousClipboard != text {
                let pasted = text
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

    private func performSwipe(
        session: DeviceSession,
        from: TargetPixelPoint,
        to: TargetPixelPoint,
        durationMs: Int,
        holdStartMs: Int = 0,
        holdEndMs: Int = 0
    ) async throws {
        let steps = max(6, min(20, durationMs / 24))
        let stepDelay = max(12, durationMs / steps)
        try await session.command(.touch(TouchCommand(contactID: 0, point: from, phase: .began)))
        if holdStartMs > 0 { try? await Task.sleep(for: .milliseconds(holdStartMs)) }
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let eased = t * (2.0 - t)
            let p = TargetPixelPoint(
                x: from.x + (to.x - from.x) * eased,
                y: from.y + (to.y - from.y) * eased
            )
            try await session.command(.touch(TouchCommand(contactID: 0, point: p, phase: .moved)))
            try? await Task.sleep(for: .milliseconds(stepDelay))
        }
        if holdEndMs > 0 { try? await Task.sleep(for: .milliseconds(holdEndMs)) }
        try await session.command(.touch(TouchCommand(contactID: 0, point: to, phase: .ended)))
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
