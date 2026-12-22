import AVFoundation
import CoreGraphics
import Foundation
import PhoneProbeCore

/// Shared interface for full-duplex realtime voice + vision + tool-calling phone operators
/// (`GeminiLiveClient` and `OpenAIRealtimeClient`).
@MainActor
protocol LiveSessionClient: AnyObject {
    var onPhase: ((PhoneDiveAttributes.ContentState.Phase, String) -> Void)? { get set }
    var onUserTranscript: ((String) -> Void)? { get set }
    var onAgentTranscript: ((String) -> Void)? { get set }
    var onNewUserTurn: (() -> Void)? { get set }
    var onStep: ((String) -> Void)? { get set }
    var onRms: ((Float) -> Void)? { get set }
    var onMicSleep: (() -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var onLog: ((String) -> Void)? { get set }
    var onConfirmRequest: ((String) async -> Bool)? { get set }
    var onConfirmSpoken: ((Bool) -> Void)? { get set }
    var conversationContext: (() -> String)? { get set }
    var onTurnRecorded: ((ConversationTurn) -> Void)? { get set }
    var micStreaming: Bool { get }

    func start()
    func setMicActive(_ active: Bool)
    func sendText(_ text: String)
    func resolveConfirm(_ yes: Bool)
    func pushScreenIfChanged(force: Bool)
    func stopPlayback()
    func close()
}

/// Skydive-grade real-time iPhone control instructions & tool schemas delegated to `ModelPrompts`.
enum LivePrompt {
    static func systemInstruction(
        for provider: AIProvider = .geminiLive,
        quietAfterActions: Bool,
        languageMode: String
    ) -> String {
        let profile: ModelPromptProfile = (provider == .openaiRealtime) ? .openaiRealtime : .geminiLive
        return ModelPrompts.systemPrompt(
            for: profile,
            languageMode: VoiceLanguages.normalize(languageMode),
            quietAfterActions: quietAfterActions
        )
    }

    static var readScreenDescription: String { ModelPrompts.readScreenDescription }
    static var listAppsDescription: String { ModelPrompts.listAppsDescription }
    static var deviceInfoDescription: String { ModelPrompts.deviceInfoDescription }
    static var runCommandsDescription: String { ModelPrompts.runCommandsDescription }
    static var phoneBrainDescription: String { ModelPrompts.phoneBrainDescription }
}

/// Full-duplex OpenAI Realtime API client (`wss://api.openai.com/v1/realtime`, 24 kHz PCM16 voice + live 768px screen + tools).
/// Uses the user's own OpenAI API key, with the same Skydive control loop as `GeminiLiveClient`.
@MainActor
final class OpenAIRealtimeClient: LiveSessionClient {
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
    /// The shared conversation memory as text. Each new connection puts it in the system instruction.
    var conversationContext: (() -> String)?
    /// A turn has new content. The same turn can arrive more than one time while it grows.
    var onTurnRecorded: ((ConversationTurn) -> Void)?
    private var recorder = LiveTurnRecorder()

    private let prefs: PhoneDivePrefs
    private let controller: PhoneController

    private var ws: URLSessionWebSocketTask?
    private var sockID = 0
    private var intentRevision = 0
    private var sessionReady = false
    private var closed = false
    private var pendingMessages: [String] = []
    private var failures = 0

    private var receiveTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    // Audio I/O (24 kHz PCM16 in & out — OpenAI Realtime native rate)
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playbackFormat: AVAudioFormat?
    private var playbackEndsAt = Date.distantPast

    private(set) var micStreaming = false
    private var micHealthy = true
    private var quietAudio = Data()
    private var queuedFollowUps: [String] = []
    private var userSpeaking = false
    private var userSpeakingSince = Date.distantPast
    private var modelBusy = false
    private var toolsRunning = 0
    private var lastActivityAt = Date()
    private var trailingFrame: Task<Void, Never>?
    private var lastFrameAt = Date.distantPast
    private var lastViewportHash: UInt64 = 0

    // Strict FIFO serial tool queue + visual progress/oscillation guard
    private struct ToolCallItem {
        let callID: String
        let name: String
        let argumentsJSON: String
        let sock: Int
    }
    private var queuedToolCalls: [ToolCallItem] = []
    private var isProcessingToolQueue = false
    private var loopGuard = LoopProgressGuard(maxNoOpRepeats: 2)
    private var screenSeq = 0
    private var lastSettledObservation: (hash: UInt64, obs: ScreenObservation, screenID: Int)?

    private var userTurn = ""
    private var agentTurn = ""
    private var actionMode = false
    private var freshUtterance = false
    private var awaitingConfirm = false
    private var confirmShownAt = Date.distantPast
    private var confirmHeardStart = false
    private var approvedRisk: String?
    private var approvedUntil = Date.distantPast

    private static let markVerbs: Set<String> = ["point", "arrow", "box", "clear"]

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
                onLog?("oai-rt: queued follow-up (\(queuedFollowUps.count)): \"\(routed.text.prefix(120))\"")
                return
            }
            controller.cancelInFlightInput()
        }
        sendTextImmediate(trimmed)
    }

    private func sendTextImmediate(_ text: String) {
        intentRevision &+= 1
        onLog?("oai-rt: typed: \"\(text.prefix(200))\"")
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
                "type": "conversation.item.create",
                "item": [
                    "type": "message",
                    "role": "user",
                    "content": [["type": "input_text", "text": text]]
                ]
            ])
            _ = await self.sendJSONAwait(["type": "response.create"])
        }
    }

    private func recordTurn() {
        if let turn = recorder.turn(appHint: controller.activeAppHint) { onTurnRecorded?(turn) }
    }

    func resolveConfirm(_ yes: Bool) {
        awaitingConfirm = false
        onConfirmSpoken?(yes)
    }

    func pushScreenIfChanged(force: Bool = false) {
        guard sessionReady, !closed else { return }
        guard toolsRunning == 0 && !isProcessingToolQueue else { return }
        guard force || micStreaming || modelBusy else { return }
        let now = Date()
        let remaining = 1.5 - now.timeIntervalSince(lastFrameAt)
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
                guard let self, self.sessionReady, !self.closed else { return }
                guard self.controller.isReady, self.lastFrameAt == now, self.toolsRunning == 0 && !self.isProcessingToolQueue else { return }
                if sampleHash != 0 { self.lastViewportHash = sampleHash }
                self.sendJSON([
                    "type": "conversation.item.create",
                    "item": [
                        "type": "message",
                        "role": "user",
                        "content": [[
                            "type": "input_image",
                            "image_url": "data:image/jpeg;base64,\(encoded.base64)"
                        ]]
                    ]
                ])
            }
        }
    }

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
        let wsMs = await sendJSONAwait([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [[
                    "type": "input_image",
                    "image_url": "data:image/jpeg;base64,\(encoded.base64)"
                ]]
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
        let key = prefs.openaiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            onError?(L10n.t("error.openai_key_missing"))
            return
        }
        sockID += 1
        let id = sockID
        sessionReady = false
        let model = prefs.openaiRealtimeModel
        let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? model
        guard let url = URL(string: "wss://api.openai.com/v1/realtime?model=\(encodedModel)") else { return }
        onLog?("oai-rt: connecting (\(model))")

        var req = URLRequest(url: url)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let task = URLSession.shared.webSocketTask(with: req)
        ws = task
        task.resume()
        sendRaw(buildSessionUpdate(), on: task)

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
        sessionReady = false
        userSpeaking = false
        modelBusy = false
        pendingMessages.removeAll()
        queuedToolCalls.removeAll()
        lastSettledObservation = nil
        receiveTask?.cancel(); receiveTask = nil
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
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
                if self.modelBusy && self.toolsRunning == 0 && !self.awaitingConfirm && idleFor > 25 {
                    self.onLog?("oai-rt: no answer for \(Int(idleFor))s, returning to ready")
                    self.modelBusy = false
                    self.onPhase?(self.micStreaming ? .listening : .idle, self.micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
                }
                let quiet = !self.userSpeaking && !self.modelBusy && self.toolsRunning == 0 && !self.awaitingConfirm
                if self.micStreaming && self.prefs.micMode == .smart && quiet && idleFor > Double(self.prefs.followUpSeconds) {
                    self.onLog?("oai-rt: mic auto-slept after \(Int(idleFor))s")
                    self.setMicActive(false)
                    self.onMicSleep?()
                }
                let disconnectAfter = Double(max(60, self.prefs.liveIdleDisconnectSeconds))
                if !self.micStreaming && self.ws != nil && self.sessionReady && quiet && idleFor > disconnectAfter {
                    self.onLog?("oai-rt: disconnecting after \(Int(idleFor))s idle")
                    self.disconnect()
                }
            }
        }
    }

    private func buildSessionUpdate() -> String {
        let memory = conversationContext?() ?? ""
        let sys = LivePrompt.systemInstruction(for: .openaiRealtime, quietAfterActions: prefs.quietAfterActions, languageMode: prefs.languageMode)
            + (memory.isEmpty ? "" : "\n\n" + memory)
        let tools: [[String: Any]] = [
            [
                "type": "function",
                "name": "read_screen",
                "description": LivePrompt.readScreenDescription,
                "parameters": ["type": "object", "properties": [:]]
            ],
            [
                "type": "function",
                "name": "list_apps",
                "description": LivePrompt.listAppsDescription,
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Optional app name to search, in any language or script."]
                    ]
                ]
            ],
            [
                "type": "function",
                "name": "device_info",
                "description": LivePrompt.deviceInfoDescription,
                "parameters": ["type": "object", "properties": [:]]
            ],
            [
                "type": "function",
                "name": "run_commands",
                "description": LivePrompt.runCommandsDescription,
                "parameters": [
                    "type": "object",
                    "properties": [
                        "commands": ["type": "string", "description": "Newline-separated PhoneDive commands."]
                    ],
                    "required": ["commands"]
                ]
            ],
            [
                "type": "function",
                "name": "phone_brain",
                "description": LivePrompt.phoneBrainDescription,
                "parameters": [
                    "type": "object",
                    "properties": [
                        "source": ["type": "string", "description": "clipboard | otp"]
                    ],
                    "required": ["source"]
                ]
            ]
        ]

        var transcriptionCfg: [String: Any] = ["model": "gpt-4o-mini-transcribe"]
        // Whisper takes one ISO-639-1 code. Auto mode sends none, so it detects the language.
        if let code = VoiceLanguages.iso639Code(for: prefs.languageMode) {
            transcriptionCfg["language"] = code
        }

        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "output_modalities": ["audio"],
                "instructions": sys,
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24000
                        ],
                        "transcription": transcriptionCfg,
                        "turn_detection": [
                            "type": "server_vad",
                            "threshold": 0.55,
                            "prefix_padding_ms": 300,
                            "silence_duration_ms": 550,
                            "create_response": true,
                            "interrupt_response": true
                        ]
                    ],
                    "output": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24000
                        ],
                        "voice": prefs.openaiVoice
                    ]
                ],
                "tools": tools,
                "tool_choice": "auto"
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func sendJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        if sessionReady, let ws {
            sendRaw(str, on: ws)
        } else {
            pendingMessages.append(str)
            if pendingMessages.count > 80 { pendingMessages.removeFirst() }
        }
    }

    private func sendJSONAwait(_ dict: [String: Any]) async -> Int {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return 0 }
        guard sessionReady, let ws else {
            pendingMessages.append(str)
            if pendingMessages.count > 80 { pendingMessages.removeFirst() }
            return 0
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            try await ws.send(.string(str))
        } catch {}
        return Int(round((CFAbsoluteTimeGetCurrent() - t0) * 1000.0))
    }

    private func sendRaw(_ str: String, on task: URLSessionWebSocketTask) {
        task.send(.string(str)) { _ in }
    }

    // MARK: - Server Events

    private func handleServerJSON(_ raw: String, sock: Int) {
        guard sock == sockID,
              let data = raw.data(using: .utf8),
              let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = ev["type"] as? String else { return }
        let now = Date()

        switch type {
        case "session.created":
            onLog?("oai-rt: socket connected (\(prefs.openaiRealtimeModel)), awaiting session.updated")

        case "session.updated":
            failures = 0
            if !sessionReady {
                sessionReady = true
                onLog?("oai-rt: GA session ready (\(prefs.openaiRealtimeModel))")
                if let ws {
                    for pending in pendingMessages { sendRaw(pending, on: ws) }
                    pendingMessages.removeAll()
                }
                pushScreenIfChanged(force: true)
            }

        case "input_audio_buffer.speech_started":
            if !awaitingConfirm {
                intentRevision &+= 1
                queuedToolCalls.removeAll()
                controller.cancelInFlightInput()
            }
            quietAudio.removeAll()
            lastActivityAt = now
            userSpeaking = true
            userSpeakingSince = now
            stopPlayback()
            freshUtterance = !awaitingConfirm
            recorder.begin(confirmAnswer: awaitingConfirm)
            if !awaitingConfirm {
                loopGuard.reset()
                onNewUserTurn?()
            } else if now.timeIntervalSince(confirmShownAt) > 0.5 {
                confirmHeardStart = true
                userTurn = ""
            }
            if toolsRunning == 0 {
                onPhase?(.listening, L10n.t("status.listening"))
            }

        case "input_audio_buffer.speech_stopped":
            lastActivityAt = now
            userSpeaking = false

        case "conversation.item.input_audio_transcription.delta":
            if let delta = ev["delta"] as? String, !delta.isEmpty {
                lastActivityAt = now
                if freshUtterance { freshUtterance = false; actionMode = false }
                userTurn += delta
                let clean = userTurn.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { onUserTranscript?(clean) }
            }

        case "conversation.item.input_audio_transcription.completed":
            lastActivityAt = now
            if freshUtterance { freshUtterance = false; actionMode = false }
            let transcript = (ev["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !transcript.isEmpty {
                userTurn = transcript
                recorder.heard(transcript)
                recordTurn()
                onUserTranscript?(transcript)
                onLog?("oai-rt: user said: \"\(transcript.prefix(200))\"")
                if awaitingConfirm && confirmHeardStart, let ans = Words.strictSpokenConfirm(transcript) {
                    resolveConfirm(ans)
                }
            }
            userTurn = ""

        case "response.created":
            modelBusy = true
            lastActivityAt = now
            agentTurn = ""

        case "response.audio.delta", "response.output_audio.delta":
            if let b64 = ev["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                modelBusy = true
                lastActivityAt = now
                if !actionMode {
                    playPCM24k(pcm)
                } else if quietAudio.count + pcm.count <= 480_000 {
                    quietAudio.append(pcm)
                }
            }

        case "response.audio_transcript.delta", "response.output_audio_transcript.delta", "response.text.delta", "response.output_text.delta":
            if let delta = ev["delta"] as? String, !delta.isEmpty {
                agentTurn += delta
                let clean = agentTurn.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && !actionMode {
                    onAgentTranscript?(clean)
                }
            }

        case "response.function_call_arguments.done":
            modelBusy = true
            lastActivityAt = now
            let callID = ev["call_id"] as? String ?? ""
            let name = ev["name"] as? String ?? ""
            let argsStr = ev["arguments"] as? String ?? "{}"
            guard !callID.isEmpty, !name.isEmpty else { return }
            if prefs.quietAfterActions && isPhoneAction(name: name, argsJSON: argsStr) && !actionMode {
                actionMode = true
                stopPlayback()
            }
            freshUtterance = false
            enqueueToolCall(ToolCallItem(callID: callID, name: name, argumentsJSON: argsStr, sock: sock))

        case "response.done":
            modelBusy = false
            lastActivityAt = now
            let said = agentTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty {
                let isQuestion = actionMode && LiveQuestionDetector.isClarifyingQuestion(said)
                let tag = !actionMode ? "spoken" : (isQuestion ? "clarification" : "muted after action")
                onLog?("oai-rt: model (\(tag)): \"\(said.prefix(200))\"")
                if isQuestion {
                    onAgentTranscript?(said)
                    if !quietAudio.isEmpty { playPCM24k(quietAudio) }
                }
                if !actionMode || isQuestion { recorder.answered(said) }
                recordTurn()
            }
            quietAudio.removeAll()
            agentTurn = ""
            if toolsRunning == 0 && !isProcessingToolQueue && !awaitingConfirm {
                if !queuedFollowUps.isEmpty {
                    let nextReq = queuedFollowUps.removeFirst()
                    sendTextImmediate(nextReq)
                } else {
                    onPhase?(micStreaming ? .listening : .idle, micStreaming ? L10n.t("status.listening") : L10n.t("status.ready"))
                }
            }

        case "error":
            let errObj = ev["error"] as? [String: Any]
            let msg = errObj?["message"] as? String ?? "OpenAI Realtime error"
            onLog?("oai-rt error: \(msg)")
            if !msg.lowercased().contains("active response") && !msg.lowercased().contains("cancellation") {
                onError?(L10n.f("error.openai_realtime", msg))
            }

        default:
            break
        }
    }

    private func handleDisconnect(detail: String, sock: Int) {
        guard sock == sockID, !closed else { return }
        let active = micStreaming || modelBusy || toolsRunning > 0
        disconnect()
        guard active else { return }
        onLog?("oai-rt: dropped (\(detail))")
        failures += 1
        let lower = detail.lowercased()
        if failures <= 2 && !lower.contains("401") && !lower.contains("403") && !lower.contains("quota") && !lower.contains("invalid_api_key") {
            let backoff = failures
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600 * backoff))
                if let self, !self.closed, self.ws == nil { self.connect() }
            }
        } else {
            failures = 0
            if micStreaming { setMicActive(false); onMicSleep?() }
            onError?(L10n.f("error.openai_realtime", detail))
        }
    }

    // MARK: - Serial Tool Queue

    private func isPhoneAction(name: String, argsJSON: String) -> Bool {
        guard name == "run_commands",
              let data = argsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmds = obj["commands"] as? String else { return false }
        for line in GeminiLiveClient.splitCommands(cmds) {
            if let parsed = Grammar.parse(String(line)), !Self.markVerbs.contains(parsed.verb) {
                return true
            }
        }
        return false
    }

    private func enqueueToolCall(_ item: ToolCallItem) {
        queuedToolCalls.append(item)
        guard !isProcessingToolQueue else { return }
        isProcessingToolQueue = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainToolQueue()
        }
    }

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
            guard item.sock == sockID else { continue }
            toolsRunning += 1
            let args: [String: Any] = item.argumentsJSON.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            onLog?("oai-rt: tool call: \(item.name)(\(item.argumentsJSON.prefix(200)))")
            onPhase?(.acting, item.name == "run_commands" ? L10n.t("status.acting") : L10n.t("status.reading_screen"))

            let resultText: String
            switch item.name {
            case "read_screen":
                if let frame = controller.latestFrame {
                    let hash = ViewportSample.from(frame.image)?.visualHash
                    let obs = await GeminiLiveClient.withTimeout(6, nil, {
                        await self.controller.observe(frame: frame, includeImage: false, annotateSoM: false)
                    })
                    _ = await pushScreenNow(cgImage: frame.image, visualHash: hash, observation: obs)
                    if let obs {
                        screenSeq += 1
                        lastSettledObservation = (hash ?? 0, obs, screenSeq)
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
                resultText = await GeminiLiveClient.withTimeout(45, "Timed out: the phone did not finish this command in 45 s. Read the screen and decide the next step.") {
                    await self.runLiveCommands(args["commands"] as? String ?? "")
                }
                recordTurn()
            default:
                resultText = "Unknown tool \(item.name)"
            }

            onLog?("oai-rt: tool result: \(resultText.replacingOccurrences(of: "\n", with: " | ").prefix(260))")
            toolsRunning -= 1
            lastActivityAt = Date()
            if item.sock == sockID {
                _ = await sendJSONAwait([
                    "type": "conversation.item.create",
                    "item": [
                        "type": "function_call_output",
                        "call_id": item.callID,
                        "output": resultText
                    ]
                ])
                // Only request the next model turn once all queued calls in this batch are answered.
                if queuedToolCalls.isEmpty {
                    modelBusy = true
                    _ = await sendJSONAwait(["type": "response.create"])
                }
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

    private func runLiveCommands(_ raw: String) async -> String {
        let revision = intentRevision
        let socket = sockID
        func interrupted() -> Bool {
            Task.isCancelled || closed || revision != intentRevision || socket != sockID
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
        let lines = GeminiLiveClient.splitCommands(raw)
        var parsedCmds: [Cmd] = []
        var parseErrors: [String] = []
        for line in lines {
            if let cmd = Grammar.parse(line) {
                parsedCmds.append(cmd)
            } else {
                parseErrors.append("\(line) -> NOT RUN: invalid command.")
            }
        }
        guard !parsedCmds.isEmpty, parseErrors.isEmpty else {
            return "Nothing ran: no valid command.\n\(parseErrors.joined(separator: "\n"))\nUse the command grammar, e.g. open \"YouTube\", tap #3, type \"lofi\", back, home."
        }

        let shortCmd = parsedCmds.map(\.raw).joined(separator: "; ").prefix(80)
        let beforeFrame = controller.latestFrame
        let beforeSample = beforeFrame.flatMap { ViewportSample.from($0.image) }
        let beforeHash = beforeSample?.visualHash ?? 0

        if beforeHash != 0 {
            let preVerdict = loopGuard.evaluateBefore(command: raw, currentHash: beforeHash)
            if case .stagnantNoOp(let repeats, _) = preVerdict {
                let liveObs: ScreenObservation?
                if let frame = beforeFrame {
                    liveObs = await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
                    _ = await pushScreenNow(cgImage: frame.image, visualHash: beforeHash)
                } else {
                    liveObs = nil
                }
                return "NO-OP BLOCKED: This exact command already ran \(repeats) times on this unchanged screen with no visual effect. Try a different element, coordinate, or stop if done.\n\(liveObs?.describe() ?? "")"
            }
        }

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

        let settleResult: SettleResult? = changedScreen
            ? await controller.waitUntilSettled(before: beforeSample, action: dominantAction)
            : nil

        guard !interrupted(), controller.isReady else { return "Control interrupted. Read the screen again." }
        let finalFrame = settleResult?.frame ?? controller.latestFrame
        let afterSample = settleResult?.sample ?? finalFrame.flatMap { ViewportSample.from($0.image) }
        let afterHash = afterSample?.visualHash ?? beforeHash
        let didChange = settleResult?.didChange ?? (afterHash != beforeHash)

        let tOcr0 = CFAbsoluteTimeGetCurrent()
        var afterObs: ScreenObservation? = if let frame = finalFrame {
            await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
        } else { nil }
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

        var guardTag = "allow"
        var guardNote = ""
        if changedScreen && beforeHash != 0 {
            let verdict = loopGuard.recordAfter(command: raw, beforeHash: beforeHash, afterHash: afterHash, visuallyChanged: didChange)
            switch verdict {
            case .allow: guardTag = "allow"
            case .stagnantNoOp(let repeats, _):
                guardTag = "stagnant(\(repeats))"
                guardNote = "\nWARNING: Repeated \(repeats) times with NO visual change. Try another approach or stop if done."
            case .oscillating(let cycle):
                guardTag = "oscillating(\(cycle))"
                guardNote = "\nWARNING: Screen is oscillating between the same states. Try another approach or stop."
            }
        }

        let totalMs = Int(round((CFAbsoluteTimeGetCurrent() - tTotal0) * 1000.0))
        let settleMs = settleResult?.settleMs ?? 0
        let reasonStr = settleResult?.reason.rawValue ?? "none"
        onLog?("BENCH[oai-rt]: cmd=\"\(shortCmd)\" hid_ms=\(hidMs) settle_ms=\(settleMs) ocr_ms=\(ocrMs) enc_ms=\(pushStats.encodeMs) ws_ms=\(pushStats.wsMs) total_ms=\(totalMs) kb=\(String(format: "%.1f", Double(pushStats.bytes) / 1024.0)) changed=\(didChange) guard=\(guardTag)")

        let diff: String = if let beforeObs, let afterObs {
            ScreenObservation.diff(beforeObs, afterObs)
        } else {
            didChange ? "screen updated" : "no visual change"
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
        let approved = await (onConfirmRequest?(question) ?? false)
        awaitingConfirm = false
        lastActivityAt = Date()
        if approved {
            approvedRisk = riskCategory
            approvedUntil = Date().addingTimeInterval(25)
        }
        return approved
    }

    // MARK: - Full-Duplex 24 kHz AVAudioEngine (VoiceProcessingIO AEC/NS)

    private func startAudioEngine() {
        var stage = "category"
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playAndRecord || session.mode != .voiceChat {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: BackgroundKeepAlive.voiceOptions)
            }
            stage = "sample rate"
            try? session.setPreferredSampleRate(24000)
            stage = "activate"
            try session.setActive(true)

            let engine = audioEngine ?? AVAudioEngine()
            audioEngine = engine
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
            let ok = AudioTapBridge.installPCMTap(sampleRate: 24000, on: input, hwFormat: hwFormat) { [weak self] data, rms in
                let b64 = data.base64EncodedString()
                Task { @MainActor [weak self] in
                    guard let self, self.micStreaming, !self.closed else { return }
                    self.onRms?(rms)
                    self.sendJSON([
                        "type": "input_audio_buffer.append",
                        "audio": b64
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
            onLog?("oai-rt: mic streaming (\(Int(hwFormat.sampleRate))Hz -> 24kHz)")
        } catch {
            onError?(L10n.f("error.realtime_audio_failed", stage, error.localizedDescription))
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
