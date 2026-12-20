import AVFoundation
import Foundation

/// Full-duplex Gemini Live client (`gemini-live-1` & `gemini-4-live`, `BidiGenerateContent`) for iOS.
/// Features 1:1 parity with Android `GeminiLive.kt` + 50s silence keep-alive for 10-minute session retention.
@MainActor
final class GeminiLiveClient {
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

    private let prefs: PhoneDivePrefs
    private let controller: PhoneController

    private var ws: URLSessionWebSocketTask?
    private var sockID = 0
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
    private var lastFrameAt = Date.distantPast
    private var lastFrameFingerprint = 0

    private var userTurn = ""
    private var agentTurn = ""
    private var turnEnded = true
    private var actionMode = false
    private var freshUtterance = false
    private var awaitingConfirm = false
    private var confirmShownAt = Date.distantPast
    private var confirmHeardStart = false
    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var approvedRisk: String?
    private var approvedUntil = Date.distantPast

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
            onPhase?(.listening, "Listening…")
            pushScreenIfChanged(force: true)
            Task { @MainActor [weak self] in
                guard let self, self.micStreaming, !self.closed else { return }
                let granted = await AVAudioApplication.requestRecordPermission()
                guard granted else {
                    self.micStreaming = false
                    self.onError?("Microphone permission denied. Allow mic access in Settings → PhoneDive.")
                    return
                }
                guard self.micStreaming, !self.closed else { return }
                self.startAudioEngine()
            }
        } else {
            stopMicCapture()
            sendJSON(["realtimeInput": ["audioStreamEnd": true]])
            if !modelBusy && toolsRunning == 0 {
                onPhase?(.idle, "Ready")
            }
        }
    }

    func sendText(_ text: String) {
        onLog?("live: typed: \"\(text.prefix(200))\"")
        toolCallsThisRequest = 0
        stopPlayback()
        ensureConnected()
        lastActivityAt = Date()
        modelBusy = true
        actionMode = false
        pushScreenIfChanged(force: true)
        sendJSON([
            "clientContent": [
                "turns": [[
                    "role": "user",
                    "parts": [["text": text]]
                ]],
                "turnComplete": true
            ]
        ])
        onPhase?(.thinking, "Thinking…")
    }

    func resolveConfirm(_ yes: Bool) {
        awaitingConfirm = false
        onConfirmSpoken?(yes)
    }

    func pushScreenIfChanged(force: Bool = false) {
        guard setupReady, !closed else { return }
        guard micStreaming || modelBusy || toolsRunning > 0 else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastFrameAt) < 1.1 { return }
        guard let frame = controller.latestFrame else { return }
        lastFrameAt = now
        let cgImage = frame.image
        Task.detached(priority: .utility) { [weak self] in
            guard let b64 = VisionEngine.encodeLiveFrame(cgImage: cgImage, maxDim: 720, quality: 0.68) else { return }
            let fp = b64.hashValue
            await MainActor.run {
                guard let self, self.setupReady, !self.closed else { return }
                if !force && fp == self.lastFrameFingerprint { return }
                self.lastFrameFingerprint = fp
                self.sendJSON([
                    "realtimeInput": [
                        "video": ["mimeType": "image/jpeg", "data": b64]
                    ]
                ])
            }
        }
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
            onError?("Add your Gemini API key in Settings first.")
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
        setupReady = false
        userSpeaking = false
        modelBusy = false
        pendingMessages.removeAll()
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
        while box.value == nil && ContinuousClock.now < deadline {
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
                // A lost "turn complete" must not leave "Thinking…" on the screen for all time.
                if self.modelBusy && self.toolsRunning == 0 && !self.awaitingConfirm && idleFor > 20 {
                    self.onLog?("live: no answer from the model for \(Int(idleFor)) s, back to ready")
                    self.modelBusy = false
                    self.onPhase?(self.micStreaming ? .listening : .idle, self.micStreaming ? "Listening…" : "Ready")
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

    private func buildSetupFrame() -> String {
        let sys = """
You are PhoneDive Live, an ultra-fast real-time iPhone voice & screen agent on iOS 27.
- Understand Arabic (all dialects including Jordanian Arabic), English, and mixed Arabic+English seamlessly.
- CRITICAL PRIVACY & NOISE RULE: If you hear distant background speech, TV, or the user talking to someone else beside them (not addressing the phone), stay COMPLETELY SILENT and call NO tools.
- SILENT ACTIONS: when the user asks you to DO something on the phone, your whole reply is tool calls. Say nothing before, between, or after the tool calls. No "okay", no "done", no summary, no offer of more help. When the task is finished, end your turn with no speech.
- Speak only in two cases: (1) the user asked a question that needs a spoken answer; (2) you cannot continue without one missing detail, then ask one short question.
- Act on each finished part of a request at once. If the user continues the sentence, continue from the current screen.
- Use fast direct commands (`open "App"`, `open "App" -> "Tab"`, `maps`, `navigate`, `yt`, `appstore`, `websearch`, `settings`, `shortcut`) whenever possible.
- Call `read_screen` whenever you need exact OCR element `#N` IDs before tapping/typing.
- The phone asks the user to confirm each risky action (send, pay, buy, delete, post, install, call). Do not ask again yourself. If a tool result says the user declined, stop that action.
- Keep spoken answers direct and concise in clear, natural Arabic or English matching the user.
"""

        let tools: [[String: Any]] = [[
            "functionDeclarations": [
                [
                    "name": "read_screen",
                    "description": "Read the current iPhone screen's numbered OCR element table (#1, #2, ...) on a 0-1000 coordinate grid.",
                    "parameters": ["type": "OBJECT", "properties": [:]]
                ],
                [
                    "name": "run_commands",
                    "description": "Execute one or more PhoneDive iOS commands separated by newlines: tap #N, tap X Y, double #N, long #N, drag #A #B, scroll down|up|left|right, type \"text\" [#N], key backspace|enter|select_all|copy|paste|undo, enter, back, home, recents, spotlight, open \"App\", open \"App\" -> \"Tab\", settings \"wifi|bluetooth|display|sound|battery|storage|notifications|location|vpn|about\", maps \"query\", navigate \"place\", yt \"query\", appstore \"app\", websearch \"query\", shortcut \"Name\", url \"https://...\".",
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
                    "description": "Read current clipboard text or extract a recent OTP code from clipboard.",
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
                        "startOfSpeechSensitivity": "START_SENSITIVITY_LOW",
                        "endOfSpeechSensitivity": "END_SENSITIVITY_HIGH",
                        "silenceDurationMs": 550
                    ],
                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS"
                ],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
                "contextWindowCompression": ["slidingWindow": [:]],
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
            if micStreaming { pushScreenIfChanged(force: true) }
            return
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
                if awaitingConfirm && now.timeIntervalSince(confirmShownAt) > 0.5 {
                    confirmHeardStart = true
                    userTurn = ""
                    turnEnded = false
                }
            } else if type == "ACTIVITY_END" {
                userSpeaking = false
            }
        }

        if let tc = msg["toolCall"] as? [String: Any] {
            modelBusy = true
            lastActivityAt = now
            if isPhoneAction(tc) && !actionMode {
                // Hard app-level silent-action rule: never speak or narrate after executing a phone action!
                actionMode = true
                stopPlayback()
            }
            freshUtterance = false
            handleToolCalls(tc, sock: sock)
        }

        guard let sc = msg["serverContent"] as? [String: Any] else { return }
        if (sc["interrupted"] as? Bool) == true { stopPlayback() }

        if let inp = sc["inputTranscription"] as? [String: Any],
           let piece = inp["text"] as? String, !piece.isEmpty {
            lastActivityAt = now
            if freshUtterance { freshUtterance = false; actionMode = false }
            if turnEnded || userTurn.isEmpty {
                userTurn = ""
                turnEnded = false
                toolCallsThisRequest = 0
                onNewUserTurn?()
            }
            userTurn += piece
            let clean = userTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                onUserTranscript?(clean)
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

        if !actionMode,
           let modelTurn = sc["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            modelBusy = true
            lastActivityAt = now
            for part in parts {
                if let inline = part["inlineData"] as? [String: Any],
                   let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/pcm"),
                   let b64 = inline["data"] as? String,
                   let pcm = Data(base64Encoded: b64) {
                    playPCM24k(pcm)
                }
            }
        }

        if (sc["turnComplete"] as? Bool) == true {
            modelBusy = false
            lastActivityAt = now
            turnEnded = true
            let said = agentTurn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty {
                let isQuestion = actionMode && (said.hasSuffix("?") || said.hasSuffix("؟"))
                let tag = !actionMode ? "spoken" : (isQuestion ? "muted, question" : "muted after action")
                onLog?("live: model (\(tag)): \"\(said.prefix(200))\"")
                if isQuestion { onAgentTranscript?(said) }
            }
            agentTurn = ""
            if toolsRunning == 0 && !awaitingConfirm {
                onPhase?(micStreaming ? .listening : .idle, micStreaming ? "Listening…" : "Ready")
            }
        }
    }

    private func handleDisconnect(detail: String, sock: Int) {
        guard sock == sockID, !closed else { return }
        let active = micStreaming || modelBusy || toolsRunning > 0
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
            onError?("Gemini Live: \(detail)")
        }
    }

    // MARK: - Tool Execution

    private func isPhoneAction(_ tc: [String: Any]) -> Bool {
        guard let calls = tc["functionCalls"] as? [[String: Any]] else { return false }
        for c in calls where (c["name"] as? String) == "run_commands" {
            let cmds = (c["args"] as? [String: Any])?["commands"] as? String ?? ""
            for line in cmds.split(separator: "\n") {
                if let parsed = Grammar.parse(String(line)), !Self.markVerbs.contains(parsed.verb) {
                    return true
                }
            }
        }
        return false
    }

    private func handleToolCalls(_ tc: [String: Any], sock: Int) {
        guard let calls = tc["functionCalls"] as? [[String: Any]] else { return }
        toolsRunning += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.toolsRunning -= 1
                self.lastActivityAt = Date()
                if self.toolsRunning == 0 {
                    self.onPhase?(self.modelBusy ? .thinking : (self.micStreaming ? .listening : .idle),
                                  self.modelBusy ? "Thinking…" : (self.micStreaming ? "Listening…" : "Ready"))
                }
            }
            var responses: [[String: Any]] = []
            for c in calls {
                let id = c["id"] as? String ?? ""
                let name = c["name"] as? String ?? ""
                let args = c["args"] as? [String: Any] ?? [:]
                self.onLog?("live: tool call: \(name)(\(String(describing: args).prefix(200)))")
                self.onPhase?(.acting, name == "run_commands" ? "Acting…" : "Reading screen…")

                let resultText: String
                switch name {
                case "read_screen":
                    if let obs = await Self.withTimeout(6, nil, { await self.controller.observe(includeImage: false, annotateSoM: false) }) {
                        resultText = "Screen \(obs.width)x\(obs.height) (\(obs.appHint))\n\(obs.describe())"
                    } else {
                        resultText = "Screen not available (connect Phone Control first)."
                    }
                case "phone_brain":
                    let src = args["source"] as? String ?? "clipboard"
                    resultText = src == "otp"
                        ? (PhoneBrain.latestOTP() ?? "No recent OTP found in clipboard.")
                        : PhoneBrain.readClipboard()
                case "run_commands":
                    // A tool call must always answer, or the model waits for all time.
                    // The confirm card has its own 30 s limit, so allow it in the limit.
                    resultText = await Self.withTimeout(45, "Timed out: the phone did not finish this command in 45 s. Read the screen and decide the next step.") {
                        await self.runLiveCommands(args["commands"] as? String ?? "")
                    }
                default:
                    resultText = "Unknown tool \(name)"
                }
                self.onLog?("live: tool result: \(resultText.replacingOccurrences(of: "\n", with: " | ").prefix(260))")
                responses.append([
                    "id": id,
                    "name": name,
                    "response": ["result": resultText]
                ])
            }
            if sock == self.sockID {
                self.sendJSON(["toolResponse": ["functionResponses": responses]])
            }
        }
    }

    /// The model can send the same command again before it sees the first result.
    /// The same commands within 4 s run only once; the copy gets the first result.
    private var lastCommands: (text: String, at: Date, result: String)?

    /// The phone tool calls since the user last spoke or typed. A runaway loop stops at the limit.
    private var toolCallsThisRequest = 0
    private static let maxToolCallsPerRequest = 14

    private func runLiveCommands(_ raw: String) async -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        toolCallsThisRequest += 1
        if toolCallsThisRequest > Self.maxToolCallsPerRequest {
            onLog?("live: step limit reached (\(Self.maxToolCallsPerRequest)), command refused: \(key.prefix(80))")
            return "STOP. This request already used \(Self.maxToolCallsPerRequest) phone steps. Do not call any tool again. "
                + "Say in one short sentence what blocked you, then wait for the user."
        }
        if let last = lastCommands, last.text == key, Date().timeIntervalSince(last.at) < 4 {
            onLog?("live: duplicate command skipped: \(key.prefix(120))")
            return last.result + "\n(This command already ran. Do not send it again.)"
        }
        let result = await runLiveCommandsNow(raw)
        lastCommands = (key, Date(), result)
        return result
    }

    private func runLiveCommandsNow(_ raw: String) async -> String {
        let before = await controller.observe(includeImage: false, annotateSoM: false)
        var logs: [String] = []
        var changedScreen = false
        var parsedAny = false
        for line in raw.split(separator: "\n") {
            guard let cmd = Grammar.parse(String(line)) else {
                logs.append("\(line) -> NOT RUN: this is not a valid command.")
                continue
            }
            parsedAny = true
            if let before, let risk = SafetyGuard.risk(for: cmd, observation: before) {
                let ok = await requestConfirmation(risk: risk)
                if !ok {
                    logs.append("\(cmd.raw) -> THE USER DECLINED. Do not try this action again.")
                    break
                }
            }
            onStep?(cmd.raw)
            let out = await controller.execute(cmd, observation: before)
            logs.append("\(cmd.raw) -> \(out.note)")
            if cmd.mutating { changedScreen = true }
        }
        if !parsedAny {
            return "Nothing ran: no valid command.\n\(logs.joined(separator: "\n"))\n"
                + "Use the command grammar, for example: open \"YouTube\", tap #3, type \"lofi\", back, home."
        }
        // An app launch or a tap takes time to draw. Without this wait, the result showed the old
        // screen, the model thought the command failed, and it sent the command again and again.
        var after = await controller.observe(includeImage: false, annotateSoM: false)
        if changedScreen, let before {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(2500))
            while after?.fingerprint == before.fingerprint && ContinuousClock.now < deadline {
                await controller.waitForFreshFrame(timeoutMs: 400)
                after = await controller.observe(includeImage: false, annotateSoM: false)
            }
        } else {
            await controller.waitForFreshFrame(timeoutMs: 600)
        }
        pushScreenIfChanged(force: true)
        let diff = (before != nil && after != nil) ? ScreenObservation.diff(before!, after!) : "updated"
        return "Executed:\n\(logs.joined(separator: "\n"))\nScreen diff: \(diff)\n\(after?.describe().prefix(2200) ?? "")"
    }

    private func requestConfirmation(risk: String) async -> Bool {
        if risk == approvedRisk && Date() < approvedUntil { return true }
        let arabic = Words.hasArabic(userTurn)
        let question = risk.hasPrefix("!")
            ? Prompt.confirmQuestion(arabic: arabic, what: String(risk.dropFirst()))
            : Prompt.riskyTap(arabic: arabic, label: risk)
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
            approvedRisk = risk
            approvedUntil = Date().addingTimeInterval(20)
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
                onError?("Could not configure microphone format (\(hwFormat.sampleRate)Hz / \(hwFormat.channelCount)ch)")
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
            onError?("Live audio failed at \(stage): \(error.localizedDescription)")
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
