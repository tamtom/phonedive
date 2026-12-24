// Adapted for PhoneDive from PallavAg/mobile-dive & JuanQuenga/skydive-ios (Apache-2.0).
import Foundation
import UIKit
@preconcurrency import WebRTC

private struct SkydiveIncoming: Sendable {
    let bytes: Data
    let arrival: TimeInterval
}

private final class SkydiveDataChannelReader: NSObject, RTCDataChannelDelegate, @unchecked Sendable {
    let stream: AsyncStream<SkydiveIncoming>
    private let sink: AsyncStream<SkydiveIncoming>.Continuation
    private let lock = NSLock()
    private var ended = false
    private let opening = AsyncStream<Void>.makeStream()

    func waitUntilOpen(_ channel: RTCDataChannel) async throws {
        guard channel.readyState != .open else { return }
        let timeout = Task { [opening] in
            try await Task.sleep(for: .seconds(15))
            opening.continuation.finish()
        }
        defer { timeout.cancel() }
        if channel.readyState != .closed {
            for await _ in opening.stream { break }
        }
        try Task.checkCancellation()
    }

    var withdrawn: Bool { lock.withLock { ended } }
    func asking() { lock.withLock { ended = false } }

    override init() {
        (stream, sink) = AsyncStream.makeStream(of: SkydiveIncoming.self, bufferingPolicy: .bufferingOldest(1024))
        super.init()
    }

    func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        if channel.readyState == .open { opening.continuation.finish() }
        if channel.readyState == .closed { finish() }
    }

    func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let event = SkydiveIncoming(bytes: buffer.data, arrival: ProcessInfo.processInfo.systemUptime)
        guard event.bytes.count <= 512 * 1024 else { finish(); return }
        if SkydiveCallLine.takesBack(event.bytes) { lock.withLock { ended = true } }
        if case .dropped = sink.yield(event) { finish() }
    }

    func finish() {
        lock.withLock { ended = true }
        opening.continuation.finish()
        sink.finish()
    }
}

/// Thread-safe audio relay so a rejoined WebRTC session keeps receiving the same ScreenCaptureKit mic stream.
private final class SkydiveMicRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var target: SkydiveSoloAudio?

    func use(_ audio: SkydiveSoloAudio?) {
        lock.withLock { target = audio }
    }

    func push(_ pcm: Data) {
        let dest = lock.withLock { target }
        dest?.pushPCM(pcm)
    }
}

/// Full-duplex OpenAI Skydive WebRTC client for PhoneDive iOS (`https://chatgpt.com/realtime/sd`),
/// implementing the same protocol, ScreenCaptureKit screen+mic streaming, action batching,
/// confirmations, and drop-recovery as `PallavAg/mobile-dive`.
@MainActor
final class SkydiveClient: LiveSessionClient {
    var onPhase: ((PhoneDiveAttributes.ContentState.Phase, String) -> Void)?
    var onUserTranscript: ((String) -> Void)?
    var onAgentTranscript: ((String) -> Void)?
    var onNewUserTurn: (() -> Void)?
    var onStep: ((String) -> Void)?
    var onRms: ((Float) -> Void)?
    var onMicSleep: (() -> Void)?
    var onError: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onConfirmRequest: ((String) async -> Bool)?
    var onConfirmSpoken: ((Bool) -> Void)?
    var conversationContext: (() -> String)?
    var onTurnRecorded: ((ConversationTurn) -> Void)?
    /// Called when Skydive invokes `computer.hangup`, the user stops sharing, or 2m quiet limit triggers.
    var onSessionEnded: (() -> Void)?
    /// Optional provider indicating local spoken reply playback is currently active (pauses quiet auto-end).
    var isSpeakingReply: (() -> Bool)?

    private(set) var micStreaming = false

    private static let sslInitialized: Void = { RTCInitializeSSL() }()

    private let prefs: PhoneDivePrefs
    private let auth: SkydiveAuth
    private let controller: PhoneController
    private let micRelay = SkydiveMicRelay()

    private var closed = false
    private var active = false
    private var capture: SkydiveCapture?
    private var sessionTask: Task<Void, Never>?
    private var rejoins = 0
    private var lineUpAt = 0.0
    private var lastActivityAt = 0.0
    private var lastAnswer: String?

    // Per-connection WebRTC state
    private var audioInput: SkydiveSoloAudio?
    private var peer: RTCPeerConnection?
    private var factory: RTCPeerConnectionFactory?
    private var channel: RTCDataChannel?
    private var micTrack: RTCAudioTrack?
    private var videoTrack: RTCVideoTrack?
    private var events: SkydiveDataChannelReader?
    private var pumpTask: Task<Void, Never>?
    private var pulseTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var beat: AsyncStream<Void>.Continuation?
    private var flushTask: Task<Void, Never>?

    private var cursor = SkydiveCursor(width: 720, height: 1280)
    private var receipts = [String: [String: Any]]()
    private var filedReceiptIDs = [String]()
    private var scene = SkydiveFreshView()
    private var viewRevision: UInt64 = 0
    private var origin = 0.0
    private var sentAt = 0.0
    private var fenceAt = 0.0
    private var switchedAt = 0.0
    private var movedAt = 0.0
    private var scrollEndedDate: Date?
    private var scrollEndedUptime = 0.0
    private var screenMoving = false
    private var lastTapAt = 0.0
    private var arrivingUntil = 0.0
    private var currentFrontPID: Int32 = 0
    private var lastContextAt = 0.0
    private var hadAXConnection = false
    private var lastAxReopenAt = 0.0
    private var recovery = SkydiveControlRecovery()
    private var micMutedForSpeech = false
    private var wanted = false
    private var sent = [(captured: Double, at: Double)]()
    private var scrolling = false
    private var checking = false
    private var accepted = false
    private var strikes = 0
    private var errors = 0
    private var trouble: (what: SkydiveTrouble, at: Double)?
    private var outbox = [[String: Any]]()
    private var heldSince = 0.0
    private var postedAt = 0.0
    private var line = SkydiveCallLine()
    private var pendingConfirmContinuation: CheckedContinuation<Bool, Never>?
    private var pendingConfirmTask: Task<Void, Never>?
    private var lastRmsAt = 0.0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private var mediaAlive: Bool {
        guard let capture else { return false }
        return capture.latestFrame != nil && (!capture.voice || now - capture.lastAudioAt < 3.0)
    }

    private var alive: Bool {
        active && channel?.readyState == .open && mediaAlive && controller.isReady && !recovery.paused
    }

    init(prefs: PhoneDivePrefs, auth: SkydiveAuth, controller: PhoneController) {
        self.prefs = prefs
        self.auth = auth
        self.controller = controller
    }

    var inPlace = false
    var prepareControl: (() async -> Bool)?
    private var lastCaptureSent = 0.0
    private var pendingText: String?
    private var startupAt = 0.0
    private var firstFrame = false
    private var preparedOffer: Task<OfferBundle, Error>?

    func start() {
        startupAt = now
        firstFrame = false
        closed = false
        rejoins = 0
        lastAnswer = nil
        guard prefs.skydiveSignedIn else {
            onError?(L10n.t("skydive.sign_in_required"))
            return
        }
        guard capture == nil else { return }

        // Pause redundant native PNG polling while ScreenCaptureKit supplies the display frames,
        // and pre-warm installed app names + HID concurrently while the user picks what to share.
        if !inPlace {
            controller.setNativePNGPaused(true)
            Task { @MainActor [weak self] in self?.controller.warmForSkydive() }
        }
        onPhase?(.thinking, L10n.t("skydive.status.share"))
        onLog?("skydive: presenting ScreenCaptureKit picker")

        let relay = micRelay
        let screen = SkydiveCapture(voice: prefs.micMode != .type, inPlace: inPlace) { [weak self] pcm, peak in
            relay.push(pcm)
            Task { @MainActor [weak self] in
                guard let self, !self.closed else { return }
                let t = self.now
                if t - self.lastRmsAt >= 0.05 {
                    self.lastRmsAt = t
                    self.onRms?(peak)
                }
            }
        }
        capture = screen
        screen.onEnd = { [weak self] reason in
            guard let self, !self.closed else { return }
            self.onLog?("skydive: capture ended (\(reason ?? "user stopped"))")
            if let reason {
                self.onError?(reason)
            }
            let notify = self.onSessionEnded
            self.close()
            notify?()
        }
        screen.onReady = { [weak self] in
            guard let self, !self.closed else { return }
            self.onPhase?(.thinking, L10n.t("skydive.status.connecting"))
            self.onLog?("skydive: screen + mic ready, connecting WebRTC")
            self.startCall(earlier: nil)
        }
        // An in-app start already has an established local route. No SDP is
        // sent to the provider until the picker succeeds.
        if !inPlace {
            preparedOffer = Task { @MainActor [weak self] in
                try Task.checkCancellation()
                guard let self, !self.closed else { throw CancellationError() }
                return try await self.createOffer()
            }
        }
        screen.present()
    }

    func setMicActive(_ active: Bool) {
        guard capture?.voice == true else { return }
        micStreaming = active
        let unmuted = active && self.active && !micMutedForSpeech
        micTrack?.isEnabled = unmuted
        audioInput?.enabled = unmuted
        if self.active {
            onPhase?(active ? .listening : .idle, active ? L10n.t("status.listening") : L10n.t("status.ready"))
        }
    }

    /// Temporarily mutes only the outgoing WebRTC mic audio while local TTS speaks on speaker,
    /// without altering the user's mic-streaming state or Live Activity phase.
    func setMicMutedForSpeech(_ muted: Bool) {
        micMutedForSpeech = muted
        let unmuted = micStreaming && active && !muted
        micTrack?.isEnabled = unmuted
        audioInput?.enabled = unmuted
    }

    func sendText(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !active, !closed, capture != nil, words.utf8.count <= 4000 {
            pendingText = words
            return
        }
        guard active, !words.isEmpty, words.utf8.count <= 4000,
              channel?.readyState == .open,
              let data = try? JSONSerialization.data(withJSONObject: [
                  "type": "input.text.append",
                  "event_id": UUID().uuidString,
                  "submission_id": UUID().uuidString,
                  "source": "typed",
                  "text": words,
              ]) else { return }
        line.moved()
        lastActivityAt = now
        _ = channel?.sendData(RTCDataBuffer(data: data, isBinary: false))
        onLog?("skydive: sent typed text (\(words.count) chars)")
    }

    func resolveConfirm(_ yes: Bool) {
        pendingConfirmTask?.cancel()
        pendingConfirmTask = nil
        if let cont = pendingConfirmContinuation {
            pendingConfirmContinuation = nil
            cont.resume(returning: yes)
        }
    }

    func pushScreenIfChanged(force: Bool) {
        if force { wanted = true }
        beat?.yield()
    }

    func stopPlayback() {}

    func close() {
        closed = true
        pendingText = nil
        preparedOffer?.cancel()
        preparedOffer = nil
        teardownConnection()
        sessionTask?.cancel()
        sessionTask = nil
        let oldCapture = capture
        capture = nil
        if let oldCapture {
            Task { await oldCapture.stop() }
        }
        micStreaming = false
        controller.setNativePNGPaused(false)
    }

    // MARK: - Connection & Rejoin Lifecycle

    private func teardownConnection() {
        active = false
        resolveConfirm(false)
        flushTask?.cancel(); flushTask = nil
        outbox.removeAll()
        micRelay.use(nil)
        audioInput?.stop()
        audioInput = nil
        pumpTask?.cancel(); pumpTask = nil
        pulseTask?.cancel(); pulseTask = nil
        monitorTask?.cancel(); monitorTask = nil
        beat?.finish(); beat = nil
        micTrack?.isEnabled = false
        videoTrack?.isEnabled = false
        events?.finish()
        channel?.delegate = nil
        channel?.close()
        peer?.close()
        peer = nil
        micTrack = nil
        videoTrack = nil
        events = nil
        channel = nil
        factory = nil
    }

    private func startCall(earlier: String?) {
        sessionTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            guard let self, !self.closed, let capture = self.capture else { return }
            do {
                if self.inPlace && earlier == nil {
                    guard await self.prepareControl?() == true else {
                        throw SkydiveAuthError(L10n.t("setup.fix_control"), accountIssue: true)
                    }
                    try Task.checkCancellation()
                } else if earlier == nil {
                    try await self.waitForActiveApp(limit: 30)
                }
                try await self.connectWebRTC(capture: capture, earlier: earlier)
            } catch is CancellationError {
                return
            } catch {
                guard !self.closed else { return }
                // Streak-only rejoin counter: a long session (>60s up) resets prior isolated drops.
                if self.now - self.lineUpAt > 60 {
                    self.rejoins = 0
                }
                let canRejoin: Bool = {
                    if let authErr = error as? SkydiveAuthError {
                        if authErr.accountIssue { return false }
                        if let t = authErr.trouble, !t.mayRejoin { return false }
                    }
                    if let t = self.trouble?.what, !t.mayRejoin { return false }
                    return self.rejoins < 3 && self.mediaAlive && self.controller.isReady
                }()
                if canRejoin {
                    self.rejoins += 1
                    self.lineUpAt = .infinity
                    let delayMs = 500 * self.rejoins * self.rejoins
                    self.onLog?("skydive: dropped (\(error.localizedDescription)); rejoining #\(self.rejoins) in \(delayMs)ms")
                    self.teardownConnection()
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    if !self.closed {
                        self.startCall(earlier: self.lastAnswer ?? "")
                    }
                } else {
                    self.onLog?("skydive: fatal error: \(error.localizedDescription)")
                    self.onError?(error.localizedDescription)
                    let notify = self.onSessionEnded
                    self.close()
                    notify?()
                }
            }
        }
    }

    private func waitForActiveApp(limit: Double) async throws {
        // Wait briefly after the ScreenCaptureKit system sheet dismisses.
        let deadline = now + limit
        while now < deadline {
            try Task.checkCancellation()
            if UIApplication.shared.applicationState == .active || rejoins > 0 { return }
            try await Task.sleep(for: .milliseconds(75))
        }
        throw SkydiveAuthError(L10n.t("setup.fix_control"), accountIssue: true)
    }

    private struct OfferBundle {
        let peer: RTCPeerConnection
        let source: RTCVideoSource
        let capturer: RTCVideoCapturer
        let channel: RTCDataChannel
        let events: SkydiveDataChannelReader
        let screen: RTCRtpTransceiver
        let sdp: String
    }

    private func createOffer() async throws -> OfferBundle {
        _ = Self.sslInitialized
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let audio = SkydiveSoloAudio()
        audioInput = audio
        micRelay.use(audio)
        let f = RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory(),
            audioDevice: audio
        )
        factory = f
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = f.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            throw SkydiveAuthError("WebRTC couldn't start.")
        }
        peer = pc
        let microphone = f.audioTrack(withTrackId: "mic")
        let source = f.videoSource(forScreenCast: true)
        let capturer = RTCVideoCapturer(delegate: source)
        let screen = f.videoTrack(with: source, trackId: "screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        microphone.isEnabled = false
        micTrack = microphone
        videoTrack = screen
        guard pc.add(microphone, streamIds: ["glide"]) != nil,
              let tx = pc.addTransceiver(with: screen, init: send) else {
            throw SkydiveAuthError("Unable to add the screen or microphone track.")
        }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true
        dc.channelId = 0
        dc.isOrdered = true
        guard let dataChannel = pc.dataChannel(forLabel: "", configuration: dc) else {
            throw SkydiveAuthError("Unable to create the Skydive command channel.")
        }
        let reader = SkydiveDataChannelReader()
        events = reader
        channel = dataChannel
        dataChannel.delegate = reader

        let offer = try await pc.offer(for: constraints)
        try Task.checkCancellation()
        try await pc.setLocalDescription(offer)
        for _ in 0..<150 where pc.iceGatheringState != .complete {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        return OfferBundle(
            peer: pc, source: source, capturer: capturer, channel: dataChannel,
            events: reader, screen: tx, sdp: pc.localDescription?.sdp ?? offer.sdp
        )
    }

    private func connectWebRTC(capture: SkydiveCapture, earlier: String?) async throws {
        let prepared = preparedOffer
        preparedOffer = nil
        if prepared == nil { teardownConnection() }
        receipts.removeAll()
        filedReceiptIDs.removeAll()
        scene = SkydiveFreshView()
        sent.removeAll()
        accepted = false
        strikes = 0
        errors = 0
        trouble = nil
        checking = false
        scrolling = false
        scrollEndedDate = nil
        scrollEndedUptime = 0
        screenMoving = false
        line = SkydiveCallLine()

        let local: OfferBundle
        if let prepared {
            local = try await prepared.value
        } else {
            local = try await createOffer()
        }
        try Task.checkCancellation()
        let pc = local.peer
        let w = Int(capture.size.width) / 2 * 2
        let h = Int(capture.size.height) / 2 * 2
        guard w > 0, h > w else {
            throw SkydiveAuthError("Keep your iPhone upright to use Skydive.")
        }
        cursor = SkydiveCursor(width: w, height: h)

        let answerSDP = try await auth.answer(
            sdp: local.sdp,
            width: w,
            height: h,
            earlier: earlier,
            aloud: prefs.ttsMode != .off,
            languageMode: prefs.languageMode
        )
        try Task.checkCancellation()
        try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answerSDP))
        try await local.events.waitUntilOpen(local.channel)
        try Task.checkCancellation()
        guard local.channel.readyState == .open else {
            throw SkydiveAuthError("Skydive couldn't connect. Check your internet connection and try again.")
        }

        let params = local.screen.sender.parameters
        params.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        params.encodings.first?.maxBitrateBps = 8_000_000
        local.screen.sender.parameters = params
        _ = pc.setBweMinBitrateBps(300_000, currentBitrateBps: 3_000_000, maxBitrateBps: 10_000_000)

        let renderer = SkydiveScreenRenderer(width: w, height: h)
        origin = now
        lineUpAt = now
        lastActivityAt = now
        active = true

        onLog?("PD_METRIC channel_ms=\(Int((now - startupAt) * 1000))")
        // Navigate safely to the Home Screen on initial connect and verify PhoneDive actually left
        // foreground with a post-Home frame before arming input/mic (matching Mobile Dive `home()`).
        let departed = now
        if earlier == nil && !inPlace {
            try await navigateHomeSafely(capture: capture, departed: departed)
        } else {
            try await verifyDestination(capture: capture)
        }
        viewRevision &+= 1
        changeView(viewRevision, after: earlier == nil ? departed : now - 0.001)
        recovery.restored()
        lastContextAt = now
        hadAXConnection = controller.uiTree.isConnected
        lastAxReopenAt = 0
        currentFrontPID = controller.uiTree.frontPID
        startForegroundMonitor()

        // Arm microphone if not Type Only.
        if capture.voice {
            micStreaming = true
            let unmuted = !micMutedForSpeech
            micTrack?.isEnabled = unmuted
            audioInput?.enabled = unmuted
            onPhase?(.listening, L10n.t("status.listening"))
        } else {
            micStreaming = false
            onPhase?(.idle, L10n.t("status.ready"))
        }
        onLog?("skydive: WebRTC live (\(w)x\(h), rejoins=\(rejoins))")

        let echoes = [0.08, 0.16, 0.3]
        let (beats, beatSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        beat = beatSink
        capture.watch { beatSink.yield() }
        pulseTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                beatSink.yield()
            }
        }
        pumpTask = Task { [weak self] in
            var stamp: Date?
            var prior = 0.0
            var echo = 0
            for await _ in beats {
                guard let self, !Task.isCancelled, self.active else { break }
                guard self.alive, !self.scrolling else { continue }
                let t = self.now
                let version = self.scene.view
                let captured = capture.lastFrameAt
                let due = self.wanted
                    || t - self.sentAt > (echo < echoes.count ? echoes[echo] : 0.95)
                    || (!self.scene.shown && t - self.switchedAt >= 0.3)
                guard version > 0, captured > 0, due || captured > prior, let image = capture.latestFrame else { continue }
                guard SkydiveScreenFit.hasContrast(image) else { continue }

                let when = Date(timeIntervalSinceReferenceDate: captured)
                let lift = self.scrollEndedDate
                let liftUptime = self.scrollEndedUptime
                let hasFreshPostLiftFrame = lift == nil || captured > liftUptime
                let activeLift = hasFreshPostLiftFrame ? lift : nil
                let prepared = await renderer.prepare(image, time: when, compareWith: due ? nil : stamp, scrollEnded: activeLift)
                guard !Task.isCancelled, self.alive, !self.scrolling else { continue }
                guard version == self.scene.view, t >= self.fenceAt else { beatSink.yield(); continue }
                if let prepared {
                    if activeLift != nil {
                        self.screenMoving = prepared.moving
                        if !prepared.moving {
                            self.scrollEndedDate = nil
                            self.scrollEndedUptime = 0
                        }
                    }
                    if !prepared.duplicate {
                        let frame = RTCVideoFrame(
                            buffer: RTCCVPixelBuffer(pixelBuffer: prepared.buffer),
                            rotation: ._0,
                            timeStampNs: Int64(t * 1e9)
                        )
                        local.source.capturer(local.capturer, didCapture: frame)
                        self.wanted = false
                        let area = SkydiveScreenFit.area(
                            of: CGSize(width: image.width, height: image.height),
                            in: CGSize(width: w, height: h)
                        )
                        if area != self.cursor.area { self.cursor = self.cursor.showing(area) }
                        self.sentAt = t
                        self.lastCaptureSent = captured
                        if !self.firstFrame {
                            self.firstFrame = true
                            self.onLog?("PD_METRIC first_frame_ms=\(Int((self.now - self.startupAt) * 1000))")
                        }
                        self.sent.append((captured, self.now))
                        if self.sent.count > 48 { self.sent.removeFirst(24) }
                        self.scene.presented(version, captured: captured, now: self.now)
                        if let text = self.pendingText {
                            self.pendingText = nil
                            self.sendText(text)
                        }
                        if self.now - self.switchedAt >= 0.3 { self.scene.still(now: self.now) }
                        stamp = when
                        echo = captured > prior ? 0 : echo + 1
                    }
                }
                prior = captured
            }
        }

        for await item in local.events.stream {
            try Task.checkCancellation()
            guard active else { return }
            try await handle(item)
        }
        if active {
            throw partingError() ?? SkydiveAuthError("Skydive disconnected. Start a new session.")
        }
    }

    // MARK: - Safe Home Landing & Independent 250 ms Foreground Monitor

    /// Presses Home and verifies PhoneDive actually transitioned to background with a fresh post-Home
    /// frame (and non-PhoneDive foreground PID when AX is connected) before arming the Skydive session.
    private func navigateHomeSafely(capture: SkydiveCapture, departed: Double) async throws {
        guard UIApplication.shared.applicationState == .active,
              await controller.performSkydiveGesture(.home) else {
            throw SkydiveAuthError(L10n.t("setup.fix_control"), accountIssue: true)
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let deadline = now + 4.0
        while now < deadline, !Task.isCancelled, active {
            try? await Task.sleep(for: .milliseconds(40))
            let leftForeground = UIApplication.shared.applicationState == .background
            let freshFrame = capture.lastFrameAt > departed && capture.latestFrame != nil
            let pid = controller.uiTree.frontPID
            let pidConfirmed = !controller.uiTree.isConnected || (pid > 0 && pid != ownPID)
            if leftForeground && (now - departed) >= 0.45 && freshFrame && pidConfirmed {
                onLog?("skydive: Home verified in \(Int((now - departed) * 1000))ms (pid=\(pid))")
                return
            }
        }
        throw SkydiveAuthError(L10n.t("setup.fix_control"), accountIssue: true)
    }

    private func verifyDestination(capture: SkydiveCapture) async throws {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let deadline = now + 5
        var gate = StableForeground()
        while now < deadline {
            let pid = controller.uiTree.frontPID
            let valid = UIApplication.shared.applicationState == .background &&
                UIApplication.shared.isProtectedDataAvailable && capture.latestFrame != nil &&
                pid != ownPID
            let samplePID: Int32 = valid ? (pid > 0 ? pid : (controller.uiTree.isConnected ? 0 : 1)) : 0
            if gate.sample(samplePID, at: now) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw SkydiveAuthError(L10n.t("setup.fix_control"), accountIssue: true)
    }

    /// Runs beside inputs every 250 ms (never blocking taps):
    /// - Detects unexpected foreground app switches via `remoteAXService` PID and immediately fences stale batches.
    /// - Silently recovers stalled AX / paired control connections without dropping ScreenCaptureKit or WebRTC.
    private func startForegroundMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            let ownPID = ProcessInfo.processInfo.processIdentifier
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.active, !self.closed else { return }
                let t = self.now
                // 2-minute quiet auto-end (paused during confirmation prompts, spoken replies, or loud mic).
                if self.pendingConfirmContinuation != nil || self.isSpeakingReply?() == true {
                    self.lastActivityAt = t
                } else if self.prefs.quietAutoEnd,
                          SkydiveQuietLimit.isOver(t - self.lastActivityAt, sound: (self.capture?.level ?? 0) > 0.2) {
                    self.onLog?("skydive: ended after \(Int(SkydiveQuietLimit.seconds))s of quiet inactivity")
                    let notify = self.onSessionEnded
                    self.close()
                    notify?()
                    return
                }
                let axConnected = self.controller.uiTree.isConnected
                if axConnected { self.hadAXConnection = true }
                let pid = self.controller.uiTree.frontPID

                if self.controller.isReady {
                    let wasPaused = self.recovery.paused
                    self.recovery.restored()
                    self.lastContextAt = t
                    // If the optional AX channel dropped after previously working, silently reopen it
                    // without ever pausing Skydive inputs or tearing down the working HID connection.
                    if self.hadAXConnection && self.controller.uiTree.isAvailable && !axConnected
                        && (t - self.lastAxReopenAt >= 3.0) {
                        self.lastAxReopenAt = t
                        self.onLog?("skydive: reopening AX channel")
                        self.controller.uiTree.reopen()
                    }
                    if pid > 0 {
                        let prev = self.currentFrontPID
                        if prev != 0 && pid != prev {
                            self.currentFrontPID = pid
                            if pid != ownPID && prev != ownPID && t >= self.arrivingUntil {
                                self.controller.clearLastTargetBundleIfSwitched()
                            }
                            if wasPaused || t >= self.arrivingUntil {
                                self.viewRevision &+= 1
                                self.changeView(self.viewRevision, after: t - 0.25)
                                self.onLog?("skydive: foreground switched \(prev) -> \(pid), fenced view #\(self.viewRevision)")
                            }
                        } else if prev == 0 {
                            self.currentFrontPID = pid
                        }
                    } else if wasPaused {
                        self.viewRevision &+= 1
                        self.changeView(self.viewRevision, after: t - 0.001)
                        self.onLog?("skydive: controls restored silently")
                    }
                    continue
                }

                // Paired HID control session stalled — run staged silent recovery without killing ScreenCaptureKit/WebRTC.
                let wasPaused = self.recovery.paused
                let action = self.recovery.step(at: t, lastValid: self.lastContextAt)
                if !wasPaused && self.recovery.paused {
                    self.fence()
                    self.onLog?("skydive: pausing input during silent control recovery")
                }
                switch action {
                case .poll:
                    break
                case .reopenContext:
                    self.onLog?("skydive: reopening AX channel")
                    self.controller.uiTree.reopen()
                case .replaceDriver:
                    self.onLog?("skydive: silently replacing paired control session (keeping screen/voice live)")
                    let ok = await self.controller.reconnectControlKeepingCapture(keepPNGPaused: true)
                    if ok {
                        self.recovery.restored()
                        self.lastContextAt = self.now
                        self.viewRevision &+= 1
                        self.changeView(self.viewRevision, after: self.now - 0.001)
                        self.onLog?("skydive: paired control replaced cleanly")
                    }
                }
            }
        }
    }

    // MARK: - View Fencing & Frame Echoes

    private func changeView(_ rev: UInt64, after time: Double) {
        guard scene.update(rev, after: time) else { return }
        switchedAt = now
        guard let first = sent.first(where: { $0.captured > time }) else { fence(); return }
        cursor = cursor.idle
        scene.presented(rev, captured: first.captured, now: first.at)
        fenceAt = max(fenceAt, first.at)
    }

    private func fence() {
        cursor = cursor.idle
        sentAt = 0
        fenceAt = now
        beat?.yield()
    }

    private func confirmFrame() {
        let done = now
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, self.active, self.sentAt < done else { return }
            self.wanted = true
            self.beat?.yield()
        }
    }

    private func settleAfterScroll(chained: Bool) async throws {
        defer {
            scrollEndedDate = nil
            scrollEndedUptime = 0
            screenMoving = false
        }
        let asked = now
        defer { onLog?("PD_METRIC scroll_wait_ms=\(Int((now - asked) * 1000))") }
        scrollEndedUptime = asked
        scrollEndedDate = Date(timeIntervalSinceReferenceDate: asked)
        try await Task.sleep(for: .milliseconds(20))
        screenMoving = true
        var lastPulse = asked
        wanted = true
        beat?.yield()
        // Only a fresh capture can release another scroll early. A still display
        // may stop producing frames, so invalidate the batch on timeout.
        while active, now - asked < 1.4 {
            try await Task.sleep(for: .milliseconds(20))
            if lastCaptureSent > asked && (chained || !screenMoving || now - lastCaptureSent >= 0.16) {
                return
            }
            if now - asked > 0.45 && lastCaptureSent <= asked { break }
            if now - lastPulse >= 0.13 {
                lastPulse = now
                wanted = true
                beat?.yield()
            }
        }
        fence()
    }

    // MARK: - DataChannel Message Handling & Receipt Batching

    private func partingError() -> SkydiveAuthError? {
        guard let trouble, now - trouble.at < 5 else { return nil }
        return SkydiveAuthError(trouble.what.userMessage, accountIssue: trouble.what.kind == .access, trouble: trouble.what)
    }

    private func postOutbox(more: Bool = false) throws {
        while !outbox.isEmpty, active {
            if more, outbox.count < 8, now - heldSince < 0.15 { return }
            let wait = postedAt + 0.025 - now
            guard wait <= 0 else {
                if flushTask == nil {
                    flushTask = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                        guard let self else { return }
                        self.flushTask = nil
                        do { try self.postOutbox() } catch {
                            self.onError?(error.localizedDescription)
                        }
                    }
                }
                return
            }
            let part = Array(outbox.prefix(16))
            let data = try SkydiveReceipt.packet(part)
            guard channel?.sendData(RTCDataBuffer(data: data, isBinary: false)) == true else {
                throw partingError() ?? SkydiveAuthError("Connection lost. Check the last action before retrying.")
            }
            outbox.removeFirst(part.count)
            postedAt = now
        }
    }

    private func askOwnerConfirm(_ body: [String: Any]) async -> Bool {
        let req = SkydiveConfirmRequest(body)
        events?.asking()
        onPhase?(.waitingConfirm, L10n.t("status.confirm"))
        onLog?("skydive: confirm requested — \(req.text)")
        guard let onConfirmRequest else { return false }

        let result: Bool = await withCheckedContinuation { cont in
            self.pendingConfirmContinuation = cont
            self.pendingConfirmTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let approved = await onConfirmRequest(req.text)
                self.resolveConfirm(approved)
            }
            Task { @MainActor [weak self] in
                let deadline = (self?.now ?? 0) + 90
                while let self, self.pendingConfirmContinuation != nil {
                    if !self.active || self.events?.withdrawn == true || self.now >= deadline {
                        self.resolveConfirm(false)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            }
        }
        if active {
            onPhase?(micStreaming ? .listening : .idle, micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
        }
        return result && active && events?.withdrawn == false
    }

    private func handle(_ packet: SkydiveIncoming) async throws {
        guard let message = try? JSONSerialization.jsonObject(with: packet.bytes) as? [String: Any] else { return }
        switch message["type"] as? String {
        case "computer.safety.started":
            checking = true
            return
        case "computer.safety.finished":
            if message["outcome"] as? String == "blocked" {
                fence()
                onLog?("skydive: safety check blocked a step")
            }
            checking = false
            return
        case "session.created":
            accepted = true
            return
        case "session.closed", "closed":
            let reason = SkydiveTrouble(["code": message["reason"] as? String ?? ""])
            onLog?("skydive: closed (\(reason.code))")
            if reason.code == "hangup" {
                let notify = onSessionEnded
                close()
                notify?()
                return
            }
            if let err = partingError() ?? (reason.code.hasSuffix("error") ? SkydiveAuthError(reason.userMessage, trouble: reason) : nil) {
                throw err
            }
            return
        case "error":
            let what = SkydiveTrouble(message)
            trouble = (what, now)
            strikes += 1
            errors += 1
            onLog?("skydive: error \(what.note) (strikes=\(strikes))")
            guard accepted, !what.ends, strikes < 12 else {
                throw SkydiveAuthError(what.userMessage, accountIssue: what.kind == .access, trouble: what)
            }
            fence()
            return
        case "computer.commands":
            accepted = true
        default:
            return
        }

        let actions = (message["updates"] as? [[String: Any]] ?? []).filter { $0["op"] as? String == "ready" }
        guard actions.count <= 128 else { throw SkydiveAuthError("Too many actions in one Skydive batch.") }

        func report(_ receipt: [String: Any]) throws {
            if outbox.isEmpty { heldSince = now }
            outbox.append(receipt)
            try postOutbox(more: true)
        }

        var fragments = [String]()
        let entryView = scene.view
        for (index, update) in actions.enumerated() {
            try Task.checkCancellation()
            guard let id = update["command_id"] as? String, !id.isEmpty, id.utf8.count < 1024 else {
                throw SkydiveAuthError("Invalid Skydive command ID. Start a new session.")
            }
            if let earlier = receipts[id] {
                try report(earlier)
                continue
            }
            let body = update["command"] as? [String: Any] ?? [:]
            var ok = false
            var decodeError: SkydiveCursor.Invalid?
            switch body["type"] as? String {
            case "computer.hangup":
                if line.mayHangUp() {
                    let notify = onSessionEnded
                    close()
                    notify?()
                    return
                }
            case "computer.confirm":
                lastActivityAt = now
                ok = await askOwnerConfirm(body)
                lastActivityAt = now
                try Task.checkCancellation()
                guard active else { return }
            case "computer.confirm.cancel", "computer.stop":
                resolveConfirm(false)
                lastActivityAt = now
                ok = true
            case "computer.ink":
                if let text = SkydiveReply.text(body), active {
                    line.said(text, question: SkydiveReply.kind(body, text: text) == .question)
                    lastActivityAt = now
                    if text != fragments.last { fragments.append(text) }
                    let combined = String(fragments.joined(separator: "\n").prefix(2048))
                    lastAnswer = combined
                    onAgentTranscript?(combined)
                    ok = true
                }
            case "computer.annotations.clear":
                ok = true
            default:
                var next = cursor
                if !checking, alive, entryView == scene.view, scene.admits(packet.arrival),
                   packet.arrival >= fenceAt,
                   !(packet.arrival < movedAt && body["type"] as? String != "computer.scroll"),
                   sentAt > 0, now - sentAt < 2, now - packet.arrival < 5 {
                    do {
                        let command = try next.decode(body, now: now)
                        cursor = next
                        switch command {
                        case .inspect, .position:
                            ok = true
                        case .wait(let seconds):
                            try await Task.sleep(for: .seconds(seconds))
                            ok = true
                        case .action(let action):
                            if let gesture = action.phoneGesture, gesture.valid {
                                // 200 ms tap->type focus grace so web inputs don't drop the first character.
                                let isTextInput: Bool = {
                                    if case .text = gesture { return true }
                                    return false
                                }()
                                let focusWait = SkydiveFocusGrace.delay(lastTapAt: lastTapAt, now: now, isTextInput: isTextInput)
                                if focusWait > 0 {
                                    try await Task.sleep(for: .seconds(focusWait))
                                }
                                try Task.checkCancellation()
                                guard active, alive, entryView == scene.view, packet.arrival >= fenceAt else { return }
                                let isDrag = gesture.isDrag
                                let isNav: Bool = {
                                    switch gesture {
                                    case .open, .home, .spotlight, .switcher: return true
                                    default: return false
                                    }
                                }()
                                if isNav { arrivingUntil = now + 2.0 }
                                scrolling = isDrag
                                defer { scrolling = false }
                                onPhase?(.acting, gesture.summary)
                                onStep?(gesture.summary)
                                let actionStart = now
                                let currentPID = controller.uiTree.frontPID
                                if currentPID > 0 && currentFrontPID > 0 && currentPID != currentFrontPID {
                                    fence()
                                } else if UIApplication.shared.applicationState == .background &&
                                            UIApplication.shared.isProtectedDataAvailable &&
                                            currentPID != ProcessInfo.processInfo.processIdentifier {
                                    ok = await controller.performSkydiveGesture(gesture)
                                    onLog?("PD_METRIC dispatch_ms=\(Int((now - actionStart) * 1000)) ok=\(ok ? 1 : 0)")
                                }
                                scrolling = false
                                if isDrag { movedAt = now }
                                if ok {
                                    if case .tap = gesture { lastTapAt = now }
                                    strikes = 0
                                    lastActivityAt = now
                                    line.moved()
                                    if isDrag {
                                        let nextBody = index + 1 < actions.count ? actions[index + 1]["command"] as? [String: Any] : nil
                                        let chained = ScrollSequence.continues(body, nextBody)
                                        try await settleAfterScroll(chained: chained)
                                    } else {
                                        confirmFrame()
                                    }
                                    if isNav {
                                        arrivingUntil = now + 1.8
                                        viewRevision &+= 1
                                        changeView(viewRevision, after: now)
                                    }
                                } else if isNav {
                                    arrivingUntil = 0
                                }
                            }
                        }
                    } catch let err as SkydiveCursor.Invalid {
                        decodeError = err
                    }
                }
            }

            if !ok, packet.arrival >= fenceAt {
                // Out-of-bounds virtual pointer move did not touch the screen: let an adjacent new
                // explicit `computer.click` proceed from an idle cursor instead of fencing the batch.
                if body["type"] as? String == "computer.move",
                   decodeError == .bounds,
                   !cursor.holding,
                   index + 1 < actions.count,
                   let nextID = actions[index + 1]["command_id"] as? String,
                   nextID != id,
                   receipts[nextID] == nil,
                   let nextBody = actions[index + 1]["command"] as? [String: Any],
                   nextBody["type"] as? String == "computer.click" {
                    cursor = cursor.idle
                } else {
                    fence()
                }
            }
            let receipt = SkydiveReceipt.result(id: id, success: ok, elapsed: now - origin)
            receipts[id] = receipt
            filedReceiptIDs.append(id)
            // Sliding receipt eviction: long sessions never hit a hard command ceiling.
            if filedReceiptIDs.count > 4000 {
                for old in filedReceiptIDs.prefix(2000) { receipts[old] = nil }
                filedReceiptIDs.removeFirst(2000)
            }
            try report(receipt)
        }
        try postOutbox()
        if active {
            onPhase?(micStreaming ? .listening : .idle, micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
        }
    }
}
