import AVFoundation
import CoreGraphics
import Foundation
import PhoneProbeCore

/// Full-duplex Gemini Live client (`gemini-live-1` & `gemini-4-live`, `BidiGenerateContent`) for iOS.
/// Features 1:1 parity with Android `GeminiLive.kt` + 50s silence keep-alive for 10-minute session retention.
@MainActor
final class GeminiLiveClient: LiveSessionClient {
    var onPhase: ((PhoneDiveAttributes.ContentState.Phase, String) -> Void)?
    var onUserTranscript: ((String) -> Void)?
    var onAgentTranscript: ((String) -> Void)?
    /// The user starts a new utterance.
    var onNewUserTurn: (() -> Void)?
    /// A phone command starts, with its grammar text.
    var onStep: ((String) -> Void)?
    var onRms: ((Float) -> Void)?
    var onMicSleep: (() -> Void)?
    var onError: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onConfirmRequest: ((String) async -> Bool)?
    var onConfirmSpoken: ((Bool) -> Void)?
    /// The shared conversation memory as text. Each new connection puts it in the system instruction.
    var conversationContext: (() -> String)?
    /// A turn has new content. The same turn can arrive more than one time while it grows.
    var onTurnRecorded: ((ConversationTurn) -> Void)?
    private var recorder = LiveTurnRecorder()
    private var lastPromptTokens = 0

    private let prefs: PhoneDivePrefs
    private let controller: PhoneController

    private var ws: URLSessionWebSocketTask?
    private var sockID = 0
    private var intentRevision = 0
    private var setupReady = false
    private var closed = false
    private var pendingMessages: [String] = []
    private var resumptionHandle: String?
    private var handleAt = Date.distantPast
    private var failures = 0

    private var receiveTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    // Audio I/O (16kHz in, 24kHz out)
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playbackFormat: AVAudioFormat?
    private var playbackEndsAt = Date.distantPast

    private(set) var micStreaming = false
    private var userSpeaking = false
    private var userSpeakingSince = Date.distantPast
    private var modelBusy = false
    private var toolsRunning = 0
    private var lastActivityAt = Date()
    private var lastKeepAliveAt = Date()
    private var trailingFrame: Task<Void, Never>?
    private var lastFrameAt = Date.distantPast
    private var lastViewportHash: UInt64 = 0

    // Strict FIFO serial tool queue + visual progress/oscillation guard
    private var queuedToolCalls: [(tc: [String: Any], sock: Int)] = []
    private var isProcessingToolQueue = false
    private var loopGuard = LoopProgressGuard(maxNoOpRepeats: 2)
    private var screenSeq = 0
    private var lastSettledObservation: (hash: UInt64, obs: ScreenObservation, screenID: Int)?

    private var userTurn = ""
    private var agentTurn = ""
    private var turnEnded = true
    private var actionMode = false
    private var quietAudio = Data()
    private var micHealthy = true
    private var queuedFollowUps: [String] = []
    private var freshUtterance = false
    private var awaitingConfirm = false
    private var confirmShownAt = Date.distantPast
    private var confirmHeardStart = false
    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var approvedRisk: String?
    private var approvedUntil = Date.distantPast
    private var cancelledToolCallIDs: Set<String> = []
    private var activeToolCallID: String?

    private static let markVerbs: Set<String> = ["point", "arrow", "box", "clear"]
    private static let silentFramePCM = Data(repeating: 0, count: 3200).base64EncodedString() // 100ms 16kHz silence

    init(prefs: PhoneDivePrefs, controller: PhoneController) {
        self.prefs = prefs
        self.controller = controller
    }

    func start() {
        closed = false
        if prefs.micMode == .live {
            setMicActive(true)
        }
    }

    func setMicActive(_ active: Bool) {
        guard micStreaming != active else { return }
        micStreaming = active
        lastActivityAt = Date()
        if active {
            userSpeaking = false
            actionMode = false
            stopPlayback()
            ensureConnected()
            onPhase?(.listening, L10n.t("status.listening"))
            pushScreenIfChanged(force: true)
            Task { @MainActor [weak self] in
                guard let self, self.micStreaming, !self.closed else { return }
                let granted = await AVAudioApplication.requestRecordPermission()
                guard granted else {
                    self.micStreaming = false
                    self.micHealthy = false
                    self.onError?(L10n.t("error.mic_denied"))
                    return
                }
                guard self.micStreaming, !self.closed else { return }
                self.micHealthy = true
                self.startAudioEngine()
            }
        } else {
            stopMicCapture()
            sendJSON(["realtimeInput": ["audioStreamEnd": true]])
            if !modelBusy && toolsRunning == 0 {
                onPhase?(.idle, L10n.t("status.ready"))
            }
        }
    }

    func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if toolsRunning > 0 || modelBusy {
            let routed = BusyRequest.route(trimmed, queueByDefault: prefs.busyMode == .queue)
            if routed.queue {
                queuedFollowUps.append(routed.text)
                onLog?("live: queued follow-up (\(queuedFollowUps.count)): \"\(routed.text.prefix(120))\"")
                return
            }
            controller.cancelInFlightInput()
        }
        sendTextImmediate(trimmed)
    }

    private func sendTextImmediate(_ text: String) {
        intentRevision &+= 1
        onLog?("live: typed: \"\(text.prefix(200))\"")
        recorder.begin()
        recorder.heard(text)
        loopGuard.reset()
        queuedToolCalls.removeAll()
        lastSettledObservation = nil
        quietAudio.removeAll()
        stopPlayback()
        ensureConnected()
        lastActivityAt = Date()
        modelBusy = true
        actionMode = false
        onPhase?(.thinking, L10n.t("status.thinking"))
        let initialFrame = controller.latestFrame
        Task { @MainActor [weak self] in
            guard let self, !self.closed else { return }
            if let frame = initialFrame {
                let hash = ViewportSample.from(frame.image)?.visualHash
                _ = await self.pushScreenNow(cgImage: frame.image, visualHash: hash)
            }
            _ = await self.sendJSONAwait([
                "clientContent": [
                    "turns": [[
                        "role": "user",
                        "parts": [["text": text]]
                    ]],
                    "turnComplete": true
                ]
            ])
        }
    }

    private func recordTurn() {
        if let turn = recorder.turn(appHint: controller.activeAppHint) { onTurnRecorded?(turn) }
    }

    func resolveConfirm(_ yes: Bool) {
        awaitingConfirm = false
        onConfirmSpoken?(yes)
    }

    /// Background idle/listening screen stream. Gated while a command is executing or animating so
    /// mid-animation frames are never pushed out of order ahead of a settled tool response.
    /// True after the log has the text of the current user turn.
    private var userTurnLogged = false

    private func logUserTurnOnce() {
        guard !userTurnLogged else { return }
        let said = userTurn.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return }
        userTurnLogged = true
        onLog?("live: user said: \"\(said)\"")
    }

    /// Splits a batch into commands at new lines, and at `|` or `;` outside quotes.
    /// Models often write `back | tap 951 525` on one line.
    static func splitCommands(_ raw: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inQuote = false
        for ch in raw {
            if ch == "\"" || ch == "“" || ch == "”" { inQuote.toggle() }
            if !inQuote && (ch == "\n" || ch == "|" || ch == ";") {
                let t = current.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(t) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let t = current.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { out.append(t) }
        return out
    }

    func pushScreenIfChanged(force: Bool = false) {
        guard setupReady, !closed else { return }
        guard toolsRunning == 0 && !isProcessingToolQueue else { return }
        guard force || micStreaming || modelBusy else { return }
        let now = Date()
        let remaining = 1.0 - now.timeIntervalSince(lastFrameAt)
        if !force && remaining > 0 {
            // A shared display can go idle immediately after the last change in a burst.
            if controller.sharingDisplay && trailingFrame == nil {
                trailingFrame = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(remaining))
                    guard let self, !Task.isCancelled else { return }
                    self.trailingFrame = nil
                    self.pushScreenIfChanged(force: false)
                }
            }
            return
        }
        guard controller.isReady, let frame = controller.latestFrame else { return }
        lastFrameAt = now
        let cgImage = frame.image
        let prevHash = lastViewportHash
        Task.detached(priority: .utility) { [weak self] in
            let sampleHash = ViewportSample.from(cgImage)?.visualHash ?? 0
            if !force && sampleHash != 0 && sampleHash == prevHash { return }
            guard let encoded = VisionEngine.encodeLiveFrame(cgImage: cgImage, maxDim: 768, quality: 0.75) else { return }
            await MainActor.run {
                guard let self, self.setupReady, !self.closed else { return }
                guard self.controller.isReady, self.lastFrameAt == now, self.toolsRunning == 0 && !self.isProcessingToolQueue else { return }
                if sampleHash != 0 { self.lastViewportHash = sampleHash }
                DiagnosticsLog.shared.traceFrame(base64: encoded.base64, tag: "idle")
                self.sendJSON([
                    "realtimeInput": [
                        "video": ["mimeType": "image/jpeg", "data": encoded.base64]
                    ]
                ])
            }
        }
    }

    /// Strictly causal frame delivery: encodes 768px Q75 masked JPEG and awaits WebSocket send completion
    /// BEFORE returning, guaranteeing `t_ws_frame_sent < t_tool_resp_sent`.
    private func pushScreenNow(cgImage: CGImage, visualHash: UInt64?, observation: ScreenObservation? = nil) async -> (encodeMs: Int, wsMs: Int, bytes: Int) {
        let socket = sockID
        let marks = prefs.setOfMarks ? Array((observation?.elements ?? []).prefix(75)) : []
        let encoded = await Task.detached(priority: .userInitiated) {
            VisionEngine.encodeLiveFrame(cgImage: cgImage, maxDim: marks.isEmpty ? 768 : 960, marks: marks)
        }.value
        guard let encoded, socket == sockID, !closed, controller.isReady else { return (0, 0, 0) }
        lastFrameAt = Date()
        if let visualHash, visualHash != 0 {
            lastViewportHash = visualHash
        }
        DiagnosticsLog.shared.traceFrame(base64: encoded.base64, tag: "settled")
        let wsMs = await sendJSONAwait([
            "realtimeInput": [
                "video": ["mimeType": "image/jpeg", "data": encoded.base64]
            ]
        ])
        return (encoded.encodeMs, wsMs, encoded.byteCount)
    }

    func stopPlayback() {
        playbackEndsAt = Date.distantPast
        playerNode?.stop()
        if audioEngine?.isRunning == true {
            playerNode?.play()
        }
    }

    func close() {
        closed = true
        micStreaming = false
        resolveConfirm(false)
        watchdogTask?.cancel(); watchdogTask = nil
        disconnect()
        teardownAudioEngine()
    }

    // MARK: - WebSocket Connection

    private func ensureConnected() {
        if ws == nil && !closed { connect() }
        if watchdogTask == nil { startWatchdog() }
    }

    private func connect() {
        guard !closed else { return }
        let key = prefs.geminiKey
        guard !key.isEmpty else {
            onError?(L10n.t("error.gemini_key_missing"))
            return
        }
        sockID += 1
        let id = sockID
        setupReady = false
        let model = prefs.geminiLiveModel
        let urlStr = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(key)"
        guard let url = URL(string: urlStr) else { return }
        onLog?("live: connecting (\(model))")

        let task = URLSession.shared.webSocketTask(with: url)
        ws = task
        task.resume()
        sendRaw(buildSetupFrame(), on: task)

        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && id == self.sockID && !self.closed {
                do {
                    let message = try await task.receive()
                    let raw: String
                    switch message {
                    case .string(let s): raw = s
                    case .data(let d): raw = String(data: d, encoding: .utf8) ?? ""
                    @unknown default: continue
                    }
                    self.handleServerJSON(raw, sock: id)
                } catch {
                    self.handleDisconnect(detail: error.localizedDescription, sock: id)
                    return
                }
            }
        }
    }

    private func disconnect() {
        sockID += 1
        trailingFrame?.cancel()
        trailingFrame = nil
        lastViewportHash = 0
        lastFrameAt = .distantPast
        setupReady = false
        userSpeaking = false
        modelBusy = false
        pendingMessages.removeAll()
        queuedToolCalls.removeAll()
        lastSettledObservation = nil
        quietAudio.removeAll()
        cancelledToolCallIDs.removeAll()
        activeToolCallID = nil
        receiveTask?.cancel(); receiveTask = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
    }

    /// Runs [work] and returns [fallback] if it takes longer than [seconds].
    @MainActor
    static func withTimeout<T>(_ seconds: Double, _ fallback: T, _ work: @escaping @MainActor () async -> T) async -> T {
        let box = TimeoutBox<T>()
        let task = Task { @MainActor in box.value = await work() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while box.value == nil && !Task.isCancelled && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if let value = box.value { return value }
        task.cancel()
        return fallback
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !self.closed else { return }
                let now = Date()
                if self.userSpeaking && now.timeIntervalSince(self.userSpeakingSince) > 60 {
                    self.userSpeaking = false
                }
                let idleFor = now.timeIntervalSince(max(self.lastActivityAt, self.playbackEndsAt))
                // A lost "turn complete" must not leave L10n.t("status.thinking") on the screen for all time.
                if self.modelBusy && self.toolsRunning == 0 && !self.awaitingConfirm && idleFor > 20 {
                    self.onLog?("live: no answer from the model for \(Int(idleFor)) s, back to ready")
                    self.modelBusy = false
                    self.onPhase?(self.micStreaming ? .listening : .idle, self.micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
                }
                let quiet = !self.userSpeaking && !self.modelBusy && self.toolsRunning == 0 && !self.awaitingConfirm

                // Auto-sleep mic in Smart PTT mode after follow-up window
                if self.micStreaming && self.prefs.micMode == .smart && quiet && idleFor > Double(self.prefs.followUpSeconds) {
                    self.onLog?("live: mic auto-slept after \(Int(idleFor))s")
                    self.setMicActive(false)
                    self.onMicSleep?()
                }

                // Keep-alive silence pulse every 50s while connection stays warm (avoids Google's 120s silent drop)
                let disconnectAfter = Double(max(45, self.prefs.liveIdleDisconnectSeconds))
                if !self.micStreaming && self.ws != nil && self.setupReady && quiet {
                    if idleFor > disconnectAfter {
                        self.onLog?("live: disconnecting after \(Int(idleFor))s idle")
                        self.disconnect()
                    } else if now.timeIntervalSince(self.lastKeepAliveAt) >= 50 {
                        self.lastKeepAliveAt = now
                        self.sendJSON([
                            "realtimeInput": [
                                "audio": ["mimeType": "audio/pcm;rate=16000", "data": Self.silentFramePCM]
                            ]
                        ])
                    }
                }
            }
        }
    }

    private var reasoning = "MINIMAL"

    private func buildSetupFrame() -> String {
        reasoning = LiveReasoning.level(model: prefs.geminiLiveModel, preference: prefs.geminiLiveReasoning)
        let behavior = reasoning == "MINIMAL" ? "BLOCKING" : "NON_BLOCKING"
        let memory = conversationContext?() ?? ""
        let sys = LivePrompt.systemInstruction(for: .geminiLive, quietAfterActions: prefs.quietAfterActions, languageMode: prefs.languageMode)
            + (memory.isEmpty ? "" : "\n\n" + memory)

        let tools: [[String: Any]] = [[
            "functionDeclarations": [
                [
                    "name": "read_screen",
                    "description": LivePrompt.readScreenDescription,
                    "behavior": behavior,
                    "parameters": ["type": "OBJECT", "properties": [:]]
                ],
                [
                    "name": "list_apps",
                    "description": LivePrompt.listAppsDescription,
                    "behavior": behavior,
                    "parameters": [
                        "type": "OBJECT",
                        "properties": [
                            "query": ["type": "STRING", "description": "Optional app name to search, in any language or script."]
                        ]
                    ]
                ],
                [
                    "name": "device_info",
                    "description": LivePrompt.deviceInfoDescription,
                    "behavior": behavior,
                    "parameters": ["type": "OBJECT", "properties": [:]]
                ],
                [
                    "name": "run_commands",
                    "description": LivePrompt.runCommandsDescription,
                    "behavior": behavior,
                    "parameters": [
                        "type": "OBJECT",
                        "properties": [
                            "commands": ["type": "STRING", "description": "Newline-separated PhoneDive commands."]
                        ],
                        "required": ["commands"]
                    ]
                ],
                [
                    "name": "phone_brain",
                    "description": LivePrompt.phoneBrainDescription,
                    "behavior": behavior,
                    "parameters": [
                        "type": "OBJECT",
                        "properties": [
                            "source": ["type": "STRING", "description": "clipboard | otp"]
                        ],
                        "required": ["source"]
                    ]
                ]
            ]
        ]]

        var resumption: [String: Any] = [:]
        if let h = resumptionHandle, Date().timeIntervalSince(handleAt) < 1800 {
            resumption["handle"] = h
        }

        let setup: [String: Any] = [
            "setup": [
                "model": "models/\(prefs.geminiLiveModel)",
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "thinkingConfig": ["thinkingLevel": reasoning],
                    "speechConfig": [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": ["voiceName": prefs.geminiVoice]
                        ]
                    ]
                ],
                "systemInstruction": ["parts": [["text": sys]]],
                "tools": tools,
                "realtimeInputConfig": [
                    "automaticActivityDetection": [
                        "disabled": false,
                        "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
                        "prefixPaddingMs": 300,
                        "silenceDurationMs": max(400, min(1800, prefs.pauseMs))
                    ],
                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS"
                ],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
                "contextWindowCompression": [
                    "triggerTokens": String(LiveContextLimit.triggerTokens),
                    "slidingWindow": ["targetTokens": String(LiveContextLimit.targetTokens)]
                ],
                "sessionResumption": resumption
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: setup),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func sendJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        if setupReady, let ws {
            sendRaw(str, on: ws)
        } else {
            pendingMessages.append(str)
            if pendingMessages.count > 80 { pendingMessages.removeFirst() }
        }
    }

    private func sendJSONAwait(_ dict: [String: Any]) async -> Int {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return 0 }
        guard setupReady, let ws else {
            pendingMessages.append(str)
            if pendingMessages.count > 80 { pendingMessages.removeFirst() }
            return 0
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            try await ws.send(.string(str))
        } catch {
            // Transport failure is surfaced by receiveTask -> handleDisconnect.
        }
        return Int(round((CFAbsoluteTimeGetCurrent() - t0) * 1000.0))
    }

    private func sendRaw(_ str: String, on task: URLSessionWebSocketTask) {
        task.send(.string(str)) { _ in }
    }

    // MARK: - Server Messages

    private func handleServerJSON(_ raw: String, sock: Int) {
        guard sock == sockID,
              let data = raw.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let now = Date()

        if msg["setupComplete"] != nil {
            failures = 0
            setupReady = true
            lastKeepAliveAt = now
            onLog?("live: connected (\(prefs.geminiLiveModel))")
            if let ws {
                for pending in pendingMessages { sendRaw(pending, on: ws) }
                pendingMessages.removeAll()
            }
            pushScreenIfChanged(force: true)
            return
        }

        if let usage = msg["usageMetadata"] as? [String: Any], let n = usage["promptTokenCount"] as? Int {
            lastPromptTokens = n
        }

        if let upd = msg["sessionResumptionUpdate"] as? [String: Any],
           let h = upd["newHandle"] as? String, !h.isEmpty,
           (upd["resumable"] as? Bool ?? true) {
            resumptionHandle = h
            handleAt = now
        }

        if msg["goAway"] != nil {
            onLog?("live: server requested reconnect (goAway)")
            let active = micStreaming || modelBusy || toolsRunning > 0
            disconnect()
            if active {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    if let self, !self.closed, self.ws == nil { self.connect() }
                }
            }
            return
        }

        if let va = msg["voiceActivity"] as? [String: Any], let type = va["type"] as? String {
            lastActivityAt = now
            if type == "ACTIVITY_START" {
                userSpeaking = true
                userSpeakingSince = now
                freshUtterance = !awaitingConfirm
                if !awaitingConfirm && (toolsRunning > 0 || !queuedToolCalls.isEmpty) {
                    intentRevision &+= 1
                    queuedToolCalls.removeAll()
                    controller.cancelInFlightInput()
                    stopPlayback()
                }
                if awaitingConfirm && now.timeIntervalSince(confirmShownAt) > 0.5 {
                    confirmHeardStart = true
                    userTurn = ""
                    turnEnded = false
                    recorder.begin(confirmAnswer: true)
                }
            } else if type == "ACTIVITY_END" {
                userSpeaking = false
            }
        }

        if let cancel = msg["toolCallCancellation"] as? [String: Any] {
            let ids = (cancel["ids"] as? [String]) ?? (cancel["functionIds"] as? [String]) ?? []
            if !ids.isEmpty {
                for cid in ids { cancelledToolCallIDs.insert(cid) }
                if cancelledToolCallIDs.count > 200 { cancelledToolCallIDs = Set(ids) }
                onLog?("live: server cancelled tool calls: \(ids.joined(separator: ", "))")
                // Drop cancelled calls from pending queue immediately
                queuedToolCalls = queuedToolCalls.compactMap { entry in
                    guard let calls = entry.tc["functionCalls"] as? [[String: Any]] else { return nil }
                    let remaining = calls.filter { cid in
                        let id = cid["id"] as? String ?? ""
                        return !cancelledToolCallIDs.contains(id)
                    }
                    guard !remaining.isEmpty else { return nil }
                    var updated = entry.tc
                    updated["functionCalls"] = remaining
                    return (updated, entry.sock)
                }
                if let active = activeToolCallID, cancelledToolCallIDs.contains(active) {
                    if awaitingConfirm { resolveConfirm(false) }
                }
            }
        }

        if let tc = msg["toolCall"] as? [String: Any] {
            modelBusy = true
            lastActivityAt = now
            if prefs.quietAfterActions && isPhoneAction(tc) && !actionMode {
                // Hard app-level silent-action rule: never speak or narrate after executing a phone action!
                actionMode = true
                stopPlayback()
            }
            freshUtterance = false
            handleToolCalls(tc, sock: sock)
        }

        guard let sc = msg["serverContent"] as? [String: Any] else { return }
        if (sc["interrupted"] as? Bool) == true {
            stopPlayback()
            quietAudio.removeAll()
            if !awaitingConfirm {
                intentRevision &+= 1
                queuedToolCalls.removeAll()
                controller.cancelInFlightInput()
                agentTurn = ""
            }
        }

        if let inp = sc["inputTranscription"] as? [String: Any],
           let piece = inp["text"] as? String, !piece.isEmpty {
            lastActivityAt = now
            if freshUtterance { freshUtterance = false; actionMode = false; quietAudio.removeAll() }
            if turnEnded || userTurn.isEmpty {
                userTurn = ""
                userTurnLogged = false
                turnEnded = false
                loopGuard.reset()
                recorder.begin(confirmAnswer: awaitingConfirm)
                onNewUserTurn?()
            }
            userTurn += piece
            let clean = userTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                onUserTranscript?(clean)
                recorder.heard(clean)
                if awaitingConfirm && confirmHeardStart, let ans = Words.strictSpokenConfirm(clean) {
                    resolveConfirm(ans)
                }
            }
        }

        if let outp = sc["outputTranscription"] as? [String: Any],
           let piece = outp["text"] as? String, !piece.isEmpty {
            agentTurn += piece
            let clean = agentTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !actionMode {
                onAgentTranscript?(clean)
            }
        }

        if let modelTurn = sc["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            modelBusy = true
            lastActivityAt = now
            for part in parts {
                if let inline = part["inlineData"] as? [String: Any],
                   let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/pcm"),
                   let b64 = inline["data"] as? String,
                   let pcm = Data(base64Encoded: b64) {
                    if !actionMode { playPCM24k(pcm) }
                    else if quietAudio.count + pcm.count <= 480_000 { quietAudio.append(pcm) }
                }
            }
        }

        let status = sc["interactionStatus"] as? String
        let utteranceEnded = sc["turnComplete"] as? Bool == true
        if status == "IN_PROGRESS" { modelBusy = true; lastActivityAt = now }
        let finished = LiveReasoning.finished(level: reasoning, status: status, turnComplete: utteranceEnded)
        if utteranceEnded || finished {
            logUserTurnOnce()
            lastActivityAt = now
            let said = agentTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty {
                let isQuestion = actionMode && LiveQuestionDetector.isClarifyingQuestion(said)
                let tag = !actionMode ? "spoken" : (isQuestion ? "clarification" : "muted after action")
                onLog?("live: model (\(tag)): \"\(said.prefix(200))\"")
                if isQuestion {
                    onAgentTranscript?(said)
                    if !quietAudio.isEmpty { playPCM24k(quietAudio) }
                }
                if !actionMode || isQuestion { recorder.answered(said) }
            }
            quietAudio.removeAll()
            agentTurn = ""
            guard finished else { return }
            turnEnded = true
            modelBusy = false
            recordTurn()
            if lastPromptTokens > 0 { onLog?("live: input tokens of this turn: \(lastPromptTokens)") }
            if toolsRunning == 0 && !awaitingConfirm {
                if !queuedFollowUps.isEmpty {
                    let nextReq = queuedFollowUps.removeFirst()
                    sendTextImmediate(nextReq)
                } else {
                    onPhase?(micStreaming ? .listening : .idle, micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
                }
            }
        }
    }

    private func handleDisconnect(detail: String, sock: Int) {
        guard sock == sockID, !closed else { return }
        let active = micStreaming || modelBusy || toolsRunning > 0
        // The server refused the setup. The resume handle can be too old, so the next try starts a new session.
        // The system instruction still holds the conversation memory.
        if !setupReady { resumptionHandle = nil }
        disconnect()
        guard active else { return }
        onLog?("live: dropped (\(detail))")
        failures += 1
        let lower = detail.lowercased()
        if failures <= 2 && !lower.contains("quota") && !lower.contains("api key") && !lower.contains("not found") {
            let backoff = failures
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600 * backoff))
                if let self, !self.closed, self.ws == nil { self.connect() }
            }
        } else {
            failures = 0
            resumptionHandle = nil
            if micStreaming { setMicActive(false); onMicSleep?() }
            onError?(L10n.f("error.gemini_live", detail))
        }
    }

    // MARK: - Tool Execution

    private func isPhoneAction(_ tc: [String: Any]) -> Bool {
        guard let calls = tc["functionCalls"] as? [[String: Any]] else { return false }
        for c in calls where (c["name"] as? String) == "run_commands" {
            let cmds = (c["args"] as? [String: Any])?["commands"] as? String ?? ""
            for line in Self.splitCommands(cmds) {
                if let parsed = Grammar.parse(line), !Self.markVerbs.contains(parsed.verb) {
                    return true
                }
            }
        }
        return false
    }

    private func handleToolCalls(_ tc: [String: Any], sock: Int) {
        queuedToolCalls.append((tc, sock))
        guard !isProcessingToolQueue else { return }
        isProcessingToolQueue = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainToolQueue()
        }
    }

    /// Strictly serial FIFO tool execution: eliminates overlapping HID gestures (`DeviceHubError 15`)
    /// and ensures each command's settled video frame is delivered BEFORE its `toolResponse`.
    private func drainToolQueue() async {
        defer {
            isProcessingToolQueue = false
            lastActivityAt = Date()
            if toolsRunning == 0 {
                onPhase?(modelBusy ? .thinking : (micStreaming ? .listening : .idle),
                         modelBusy ? L10n.t("status.thinking") : (micStreaming ? L10n.t("status.listening") : L10n.t("status.ready")))
            }
        }
        while !queuedToolCalls.isEmpty && !closed {
            let item = queuedToolCalls.removeFirst()
            guard item.sock == sockID,
                  let calls = item.tc["functionCalls"] as? [[String: Any]] else { continue }
            toolsRunning += 1
            var responses: [[String: Any]] = []
            let revision = intentRevision
            for c in calls {
                guard revision == intentRevision, item.sock == sockID, !closed else { break }
                let id = c["id"] as? String ?? ""
                let name = c["name"] as? String ?? ""
                let args = c["args"] as? [String: Any] ?? [:]
                if !id.isEmpty && cancelledToolCallIDs.contains(id) {
                    onLog?("live: skipping cancelled tool call \(name) (\(id))")
                    continue
                }
                activeToolCallID = id
                defer { if activeToolCallID == id { activeToolCallID = nil } }
                logUserTurnOnce()
                onLog?("live: tool call: \(name)(\(String(describing: args).prefix(200)))")
                DiagnosticsLog.shared.traceText("call-\(name)", (args["commands"] as? String) ?? String(describing: args))
                onPhase?(.acting, name == "run_commands" ? L10n.t("status.acting") : L10n.t("status.reading_screen"))

                let resultText: String
                switch name {
                case "read_screen":
                    if let frame = controller.latestFrame {
                        let hash = ViewportSample.from(frame.image)?.visualHash
                        let tOcr = CFAbsoluteTimeGetCurrent()
                        let obs = await Self.withTimeout(6, nil, {
                            await self.controller.observe(frame: frame, includeImage: false, annotateSoM: false)
                        })
                        let ocrMs = Int(round((CFAbsoluteTimeGetCurrent() - tOcr) * 1000.0))
                        let push = await pushScreenNow(cgImage: frame.image, visualHash: hash, observation: obs)
                        if let obs {
                            screenSeq += 1
                            lastSettledObservation = (hash ?? 0, obs, screenSeq)
                            onLog?("BENCH: cmd=\"read_screen\" hid_ms=0 settle_ms=0 first_delta_ms=- reason=read frames=0 ocr_ms=\(ocrMs) enc_ms=\(push.encodeMs) ws_ms=\(push.wsMs) total_ms=\(ocrMs + push.encodeMs + push.wsMs) kb=\(String(format: "%.1f", Double(push.bytes) / 1024.0)) changed=false guard=allow")
                            resultText = "[Screen #\(screenSeq)] Screen \(obs.width)x\(obs.height) (\(obs.appHint))\n\(obs.describe())"
                        } else {
                            resultText = "Screen not available (connect Phone Control first)."
                        }
                    } else {
                        resultText = "Screen not available (connect Phone Control first)."
                    }
                case "list_apps":
                    let q = args["query"] as? String ?? ""
                    resultText = AppCatalog.formatListResponse(query: q, installedApps: controller.launcher.installedApps(), limit: 25)
                case "device_info":
                    resultText = LocalTools.deviceSummary(activeApp: controller.activeAppHint)
                case "phone_brain":
                    let src = args["source"] as? String ?? "clipboard"
                    resultText = src == "otp"
                        ? (PhoneBrain.latestOTP() ?? "No recent OTP found in clipboard.")
                        : PhoneBrain.readClipboard()
                case "run_commands":
                    resultText = await Self.withTimeout(45, "Timed out: the phone did not finish this command in 45 s. Read the screen and decide the next step.") {
                        await self.runLiveCommands(args["commands"] as? String ?? "", callID: id)
                    }
                    recordTurn()
                default:
                    resultText = "Unknown tool \(name)"
                }
                if !id.isEmpty && cancelledToolCallIDs.contains(id) {
                    onLog?("live: dropping toolResponse for cancelled call \(name) (\(id))")
                    continue
                }
                onLog?("live: tool result: \(resultText.replacingOccurrences(of: "\n", with: " | ").prefix(260))")
                DiagnosticsLog.shared.traceText("result-\(name)", resultText)
                responses.append([
                    "id": id,
                    "name": name,
                    "response": ["result": resultText]
                ])
            }
            toolsRunning -= 1
            lastActivityAt = Date()
            if revision == intentRevision && item.sock == sockID && !responses.isEmpty {
                _ = await sendJSONAwait(["toolResponse": ["functionResponses": responses]])
            }
        }
    }

    private static func actionKind(for cmd: Cmd) -> ScreenSettleTracker.ActionKind {
        switch cmd.verb {
        case "open", "appsearch", "settings", "maps", "navigate", "yt", "appstore", "playstore",
             "websearch", "whatsapp", "sms", "mail", "call", "shortcut", "timer", "alarm", "url",
             "home", "recents", "spotlight", "notifications", "quicksettings":
            return .appLaunch
        case "type", "replace", "key", "enter", "set_clip":
            return .typeOrKey
        default:
            return .tapOrGesture
        }
    }

    private static func mergeActionKind(_ a: ScreenSettleTracker.ActionKind, _ b: ScreenSettleTracker.ActionKind) -> ScreenSettleTracker.ActionKind {
        if a == .appLaunch || b == .appLaunch { return .appLaunch }
        if a == .tapOrGesture || b == .tapOrGesture { return .tapOrGesture }
        return .typeOrKey
    }

    private func staleRefReason(for cmd: Cmd, liveObs: ScreenObservation?, liveHash: UInt64) -> String? {
        if ["tap","long","double","swipe","drag"].contains(cmd.verb), !cmd.nums.isEmpty,
           (lastViewportHash == 0 || liveHash != lastViewportHash) {
            return "the displayed image changed before the gesture"
        }
        let refs = [cmd.ref, cmd.ref2].compactMap { $0 }
        guard !refs.isEmpty else { return nil }
        guard let cached = lastSettledObservation, let liveObs,
              refs.allSatisfy({ liveObs.sameTarget($0, as: cached.obs) }) else {
            return "missing or changed target #\(refs[0])"
        }
        return nil
    }

    private func runLiveCommands(_ raw: String, callID: String = "") async -> String {
        let revision = intentRevision
        let socket = sockID
        func interrupted() -> Bool {
            Task.isCancelled || closed || revision != intentRevision || socket != sockID || cancelledToolCallIDs.contains(callID)
        }
        let initialHealth = ExecutionHealthGate.check(
            screenReady: controller.isReady,
            inputReady: controller.inputReady,
            voiceRequired: micStreaming,
            micHealthy: micHealthy
        )
        if case .paused(let reason) = initialHealth {
            return "Actions paused (\(reason)). No commands ran."
        }
        let tTotal0 = CFAbsoluteTimeGetCurrent()
        let lines = Self.splitCommands(raw)
        var parsedCmds: [Cmd] = []
        var parseErrors: [String] = []
        for line in lines {
            if let cmd = Grammar.parse(line) {
                parsedCmds.append(cmd)
            } else {
                parseErrors.append("\(line) -> NOT RUN: this is not a valid command.")
            }
        }
        guard !parsedCmds.isEmpty, parseErrors.isEmpty else {
            return "Nothing ran: no valid command.\n\(parseErrors.joined(separator: "\n"))\n"
                + "Use the command grammar, for example: open \"YouTube\", tap #3, type \"lofi\", back, home."
        }

        let shortCmd = parsedCmds.map(\.raw).joined(separator: "; ").prefix(80)
        let beforeFrame = controller.latestFrame
        let beforeSample = beforeFrame.flatMap { ViewportSample.from($0.image) }
        let beforeHash = beforeSample?.visualHash ?? 0

        // Visual-state stagnation guard: NEVER replay a stale cached screen; inspect and send the live screen.
        if beforeHash != 0 {
            let preVerdict = loopGuard.evaluateBefore(command: raw, currentHash: beforeHash)
            if case .stagnantNoOp(let repeats, _) = preVerdict {
                let liveObs: ScreenObservation?
                var pushStats = (encodeMs: 0, wsMs: 0, bytes: 0)
                let tOcr = CFAbsoluteTimeGetCurrent()
                if let frame = beforeFrame {
                    liveObs = await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
                    pushStats = await pushScreenNow(cgImage: frame.image, visualHash: beforeHash)
                } else {
                    liveObs = nil
                }
                let ocrMs = Int(round((CFAbsoluteTimeGetCurrent() - tOcr) * 1000.0))
                let totalMs = Int(round((CFAbsoluteTimeGetCurrent() - tTotal0) * 1000.0))
                onLog?("BENCH: cmd=\"\(shortCmd)\" hid_ms=0 settle_ms=0 first_delta_ms=- reason=noVisualChange frames=0 ocr_ms=\(ocrMs) enc_ms=\(pushStats.encodeMs) ws_ms=\(pushStats.wsMs) total_ms=\(totalMs) kb=\(String(format: "%.1f", Double(pushStats.bytes) / 1024.0)) changed=false guard=stagnant_pre(\(repeats))")
                return "NO-OP BLOCKED: This exact command already ran \(repeats) times on this unchanged screen with no visual effect. Do NOT repeat it. Look at the live screen below and try a different element, coordinate, or stop if done.\n\(liveObs?.describe() ?? "")"
            }
        }

        // Reuse cached settled OCR in 0 ms when the screen hash hasn't changed; only OCR when needed for #N or SafetyGuard.
        let needsBeforeObs = parsedCmds.contains { cmd in
            cmd.ref != nil || cmd.ref2 != nil || cmd.verb == "confirm" || cmd.verb == "search"
                || cmd.verb == "scroll_until" || cmd.verb == "hide_keyboard"
                || ["tap", "double", "long", "type", "replace", "type_enter"].contains(cmd.verb)
        }
        let beforeObs: ScreenObservation?
        if let cached = lastSettledObservation, beforeHash != 0, cached.hash == beforeHash {
            beforeObs = cached.obs
        } else if needsBeforeObs, let frame = beforeFrame {
            beforeObs = await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
        } else {
            beforeObs = nil
        }

        // Reject stale `#N` actions when the screen changed since the last OCR table sent to the model.
        if let reason = parsedCmds.lazy.compactMap({ self.staleRefReason(for: $0, liveObs: beforeObs, liveHash: beforeHash) }).first {
            if let frame = beforeFrame {
                _ = await pushScreenNow(cgImage: frame.image, visualHash: beforeHash)
            }
            if let beforeObs {
                screenSeq += 1
                lastSettledObservation = (beforeHash, beforeObs, screenSeq)
            }
            return "STALE SCREEN: \(reason). Nothing ran. Use the fresh [Screen #\(screenSeq)] table below:\n\(beforeObs?.describe() ?? "")"
        }

        var logs = parseErrors
        var changedScreen = false
        var dominantAction: ScreenSettleTracker.ActionKind = .typeOrKey
        let tHid0 = CFAbsoluteTimeGetCurrent()
        var currentObs = beforeObs

        for (idx, cmd) in parsedCmds.enumerated() {
            guard !interrupted() else { logs.append("stopped: interrupted"); break }
            let stepHealth = ExecutionHealthGate.check(
                screenReady: controller.isReady,
                inputReady: controller.inputReady,
                voiceRequired: micStreaming,
                micHealthy: micHealthy
            )
            if case .paused(let reason) = stepHealth {
                logs.append("paused before \(cmd.raw): \(reason)")
                break
            }
            if let risk = SafetyGuard.risk(for: cmd, observation: currentObs) {
                let ok = await requestConfirmation(risk: risk)
                if !ok {
                    logs.append("\(cmd.raw) -> THE USER DECLINED. Do not try this action again.")
                    break
                }
            }
            guard !interrupted() else { logs.append("stopped: interrupted"); break }
            if idx == 0, ["tap","long","double","swipe","drag"].contains(cmd.verb),
               controller.currentViewportSample()?.visualHash != beforeHash {
                logs.append("STALE SCREEN: the target changed before dispatch. Nothing ran.")
                break
            }
            onStep?(cmd.raw)
            let out = await controller.execute(cmd, observation: currentObs)
            logs.append("\(cmd.raw) -> \(out.note)")
            guard out.ok, !interrupted() else { break }
            recorder.did(cmd.raw)
            if cmd.mutating {
                changedScreen = true
                dominantAction = Self.mergeActionKind(dominantAction, Self.actionKind(for: cmd))
            }
            if idx + 1 < parsedCmds.count && (cmd.screenChanging || cmd.isDrawing) {
                let next = parsedCmds[idx + 1]
                if let obs = currentObs, let checked = await controller.nextBatchObservation(after: cmd, next: next, on: obs) {
                    currentObs = checked
                    continue
                }
                // Navigation invalidates all remaining references and visual coordinates.
                logs.append("stopped before \(next.raw): inspect the updated screen and continue")
                break
            }
        }
        if interrupted() { return "Interrupted. Check the current screen before continuing." }
        let hidMs = Int(round((CFAbsoluteTimeGetCurrent() - tHid0) * 1000.0))

        // Event-driven pixel settle (zero hardcoded delays, zero OCR polling loop).
        let settleResult: SettleResult?
        if changedScreen {
            settleResult = await controller.waitUntilSettled(before: beforeSample, action: dominantAction)
        } else {
            settleResult = nil
        }

        guard !interrupted(), controller.isReady else { return "Control interrupted. Read the screen again." }
        let finalFrame = settleResult?.frame ?? controller.latestFrame
        let afterSample = settleResult?.sample ?? finalFrame.flatMap { ViewportSample.from($0.image) }
        let afterHash = afterSample?.visualHash ?? beforeHash
        let didChange = settleResult?.didChange ?? (afterHash != beforeHash)

        // Single OCR pass on the settled frame + synchronous masked JPEG send BEFORE toolResponse.
        let tOcr0 = CFAbsoluteTimeGetCurrent()
        var afterObs: ScreenObservation?
        if let frame = finalFrame {
            afterObs = await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
        } else {
            afterObs = nil
        }
        // Outcome verification & 1-shot safe missed-tap recovery (Action #14).
        if parsedCmds.count == 1, let singleCmd = parsedCmds.first, singleCmd.verb == "tap",
           !didChange, !interrupted(), SafetyGuard.risk(for: singleCmd, observation: beforeObs) == nil {
            switch ActionOutcomeVerifier.verify(cmd: singleCmd, before: beforeObs, after: afterObs, visuallyChanged: didChange, allowRetry: true) {
            case .retryTarget(let freshTarget):
                let retryCmd = Cmd(verb: "tap", ref: freshTarget.id, raw: "tap #\(freshTarget.id)")
                let retryOut = await controller.execute(retryCmd, observation: afterObs)
                if retryOut.ok {
                    logs.append("auto-retry \(retryCmd.raw) -> \(retryOut.note)")
                    if let retrySettle = await controller.waitUntilSettled(before: afterSample, action: .tapOrGesture) {
                        afterObs = await controller.observe(frame: retrySettle.frame, includeImage: false, annotateSoM: false)
                    }
                }
            case .unverified(let reason):
                logs.append("verify: \(reason)")
            case .verified:
                break
            }
        }
        let ocrMs = Int(round((CFAbsoluteTimeGetCurrent() - tOcr0) * 1000.0))

        guard !interrupted(), controller.isReady else { return "Control interrupted. Read the screen again." }
        var pushStats = (encodeMs: 0, wsMs: 0, bytes: 0)
        if let frame = finalFrame {
            pushStats = await pushScreenNow(cgImage: frame.image, visualHash: afterHash, observation: afterObs)
        }
        if let afterObs {
            screenSeq += 1
            lastSettledObservation = (afterHash, afterObs, screenSeq)
        }

        // Record visual progress & detect stagnation or oscillation.
        var guardTag = "allow"
        var guardNote = ""
        if changedScreen && beforeHash != 0 {
            let verdict = loopGuard.recordAfter(
                command: raw,
                beforeHash: beforeHash,
                afterHash: afterHash,
                visuallyChanged: didChange
            )
            switch verdict {
            case .allow:
                guardTag = "allow"
            case .stagnantNoOp(let repeats, _):
                guardTag = "stagnant(\(repeats))"
                guardNote = "\nWARNING: This command repeated \(repeats) times with NO visual change. Try a different element/coordinate, scroll, or stop if the goal is already met."
            case .oscillating(let cycle):
                guardTag = "oscillating(\(cycle))"
                guardNote = "\nWARNING: Screen is oscillating between the same two states. Do NOT repeat the same cycle; try another approach or stop."
            }
        }

        let totalMs = Int(round((CFAbsoluteTimeGetCurrent() - tTotal0) * 1000.0))
        let settleMs = settleResult?.settleMs ?? 0
        let firstDeltaStr = settleResult?.firstDeltaMs.map(String.init) ?? "-"
        let reasonStr = settleResult?.reason.rawValue ?? "none"
        let framesObs = settleResult?.framesObserved ?? 0
        onLog?("BENCH: cmd=\"\(shortCmd)\" hid_ms=\(hidMs) settle_ms=\(settleMs) first_delta_ms=\(firstDeltaStr) reason=\(reasonStr) frames=\(framesObs) ocr_ms=\(ocrMs) enc_ms=\(pushStats.encodeMs) ws_ms=\(pushStats.wsMs) total_ms=\(totalMs) kb=\(String(format: "%.1f", Double(pushStats.bytes) / 1024.0)) changed=\(didChange) guard=\(guardTag)")

        let diff: String
        if let beforeObs, let afterObs {
            diff = ScreenObservation.diff(beforeObs, afterObs)
        } else {
            diff = didChange ? "screen updated" : "no visual change"
        }
        return "[Screen #\(screenSeq)] Executed:\n\(logs.joined(separator: "\n"))\nVisual: \(didChange ? "changed" : "unchanged") (\(reasonStr), \(settleMs)ms) | Text diff: \(diff)\(guardNote)\n\(afterObs?.describe() ?? "")"
    }

    private func requestConfirmation(risk: String) async -> Bool {
        let riskCategory = SafetyGuard.category(for: risk)
        if riskCategory == approvedRisk && Date() < approvedUntil { return true }
        let promptLang = (Words.hasArabic(userTurn) || VoiceLanguages.iso639Code(for: prefs.languageMode) == "ar") ? "ar" : prefs.appLanguage.rawValue
        let question = risk.hasPrefix("!")
            ? Prompt.confirmQuestion(lang: promptLang, what: String(risk.dropFirst()))
            : Prompt.riskyTap(lang: promptLang, label: risk)
        awaitingConfirm = true
        confirmHeardStart = false
        confirmShownAt = Date()
        if !micStreaming { setMicActive(true) }

        let approved: Bool
        if let handler = onConfirmRequest {
            approved = await handler(question)
        } else {
            approved = false
        }
        awaitingConfirm = false
        lastActivityAt = Date()
        if approved {
            approvedRisk = riskCategory
            approvedUntil = Date().addingTimeInterval(25)
        }
        return approved
    }

    // MARK: - Full-Duplex AVAudioEngine (VoiceProcessingIO AEC/NS)

    private func startAudioEngine() {
        var stage = "category"
        do {
            let session = AVAudioSession.sharedInstance()
            // In the background, iOS refuses a category change (error '!int'). The keep-alive already
            // sets this category for the session, so the island Talk button works from another app.
            if session.category != .playAndRecord || session.mode != .voiceChat {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: BackgroundKeepAlive.voiceOptions)
            }
            stage = "sample rate"
            try? session.setPreferredSampleRate(16000)
            stage = "activate"
            try session.setActive(true)

            let engine = audioEngine ?? AVAudioEngine()
            audioEngine = engine

            // Enable Apple hardware acoustic echo cancellation & noise suppression
            try? engine.inputNode.setVoiceProcessingEnabled(true)

            let player = playerNode ?? AVAudioPlayerNode()
            if playerNode == nil {
                playerNode = player
                engine.attach(player)
                let fmt24k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
                playbackFormat = fmt24k
                engine.connect(player, to: engine.mainMixerNode, format: fmt24k)
            }

            let input = engine.inputNode
            let hwFormat = input.outputFormat(forBus: 0)
            let ok = AudioTapBridge.installPCM16kTap(on: input, hwFormat: hwFormat) { [weak self] data, rms in
                let b64 = data.base64EncodedString()
                Task { @MainActor [weak self] in
                    guard let self, self.micStreaming, !self.closed else { return }
                    self.onRms?(rms)
                    self.sendJSON([
                        "realtimeInput": [
                            "audio": ["mimeType": "audio/pcm;rate=16000", "data": b64]
                        ]
                    ])
                }
            }
            guard ok else {
                onError?(L10n.f("error.mic_format", hwFormat.sampleRate, hwFormat.channelCount))
                return
            }

            if !engine.isRunning {
                stage = "engine start"
                engine.prepare()
                try engine.start()
            }
            if !player.isPlaying { player.play() }
            onLog?("live: mic streaming (\(Int(hwFormat.sampleRate))Hz -> 16kHz)")
        } catch {
            onError?(L10n.f("error.live_audio_failed", stage, error.localizedDescription))
        }
    }

    private func stopMicCapture() {
        audioEngine?.inputNode.removeTap(onBus: 0)
    }

    private func teardownAudioEngine() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
    }

    private func playPCM24k(_ pcm: Data) {
        guard let player = playerNode, let fmt = playbackFormat else { return }
        let sampleCount = pcm.count / 2
        guard sampleCount > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(sampleCount)),
              let dst = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(sampleCount)
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                dst[i] = Float(samples[i]) / 32768.0
            }
        }
        let duration = Double(sampleCount) / 24000.0
        playbackEndsAt = max(playbackEndsAt, Date()).addingTimeInterval(duration)
        if audioEngine?.isRunning != true { try? audioEngine?.start() }
        if !player.isPlaying { player.play() }
        player.scheduleBuffer(buf, completionHandler: nil)
    }
}

@MainActor private final class TimeoutBox<T> { var value: T? }
