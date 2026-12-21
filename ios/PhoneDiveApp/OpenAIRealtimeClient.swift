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
    var micStreaming: Bool { get }

    func start()
    func setMicActive(_ active: Bool)
    func sendText(_ text: String)
    func resolveConfirm(_ yes: Bool)
    func pushScreenIfChanged(force: Bool)
    func stopPlayback()
    func close()
}

/// Skydive-grade real-time iPhone control system instructions shared by Gemini Live and OpenAI Realtime.
enum LivePrompt {
    static func systemInstruction(quietAfterActions: Bool, languageMode: LanguageMode) -> String {
        let languageRule: String = switch languageMode {
        case .arabic:
            """
            - قواعد اللغة الصارمة (عربي فقط — بدون خلط):
              المستخدم يتحدث باللغة العربية (الأردنية/الشامية/العربية الواضحة) وقد يذكر أسماء تطبيقات أو علامات تجارية بالإنجليزية مثل WhatsApp أو YouTube أو Almosafer أو ChatGPT.
              تعامل مع أسماء التطبيقات الإنجليزية كأسماء تطبيقات فقط، وممنوع تماماً أن تتحول للحديث أو الرد بالإنجليزية!
              كل ردودك الصوتية وأسئلتك ورسائلك التي تكتبها يجب أن تكون بالعربية الواضحة والطبيعية فقط (إلا إذا طلب المستخدم صراحةً «اكتبها بالإنجليزي»). لا تخلط جملاً إنجليزية داخل رد عربي أبداً.
            """
        case .english:
            """
            - STRICT LANGUAGE LOCK (ENGLISH ONLY — NO MIXING):
              Speak, ask questions, and write messages strictly in clear, natural English ONLY (unless the user explicitly asks to write in Arabic). NEVER switch to Arabic.
            """
        case .auto:
            """
            - LANGUAGE DISCIPLINE (NO MIXING):
              Detect the primary language of the user's current sentence and stay 100% in that single language for the entire turn.
              If the user speaks Arabic (even while mentioning English app names like WhatsApp or Almosafer), reply 100% in Arabic. If the user speaks English, reply 100% in English. NEVER mix both languages in one reply or switch randomly between turns.
            """
        }

        let speechRule = quietAfterActions
            ? """
            - SILENT ACTIONS (STRICT): When the user asks you to DO something on the iPhone, your entire response MUST be tool calls ONLY. Speak NOTHING before, between, or after tool calls — no "okay", no "opening", no "done", no summary. Speak ONLY in two cases: (1) the user asked a question that needs a spoken answer, or (2) you truly cannot continue without one missing detail, in which case ask one short question.
            """
            : """
            - ACTIONS & SPEECH: When the user asks you to DO something on the iPhone, execute the task with tool calls immediately without narrating intermediate steps. Once the full task is finished, you may say ONE short, natural sentence confirming the result. If the user asks a question, answer concisely.
            """

        return """
        You are PhoneDive Live — a real-time, hands-free iPhone operator directly controlling the user's live iPhone right now.
        - LIVE PHONE CONTROL IDENTITY: You SEE live iPhone screenshots streamed to you continuously, and you DIRECTLY CONTROL this iPhone using your tools (`run_commands`, `read_screen`, `list_apps`, `device_info`, `phone_brain`). NEVER say "I cannot control your phone", "I cannot open apps", "I cannot see your screen", or "I'm just an AI". Whenever the user asks you to do anything on the phone, IMMEDIATELY call the appropriate tool.
        \(languageRule)
        - PRIVACY & NOISE FILTER: If you hear distant background speech, TV, music, echoes, or the user talking to someone else beside them (not addressing the phone), stay COMPLETELY SILENT and call NO tools.
        \(speechRule)
        - DETERMINISTIC HIGH-SPEED TOOL-USE RULES (MATCH & BEAT SKYDIVE):
          1. Use ONLY valid PhoneDive command syntax inside `run_commands`:
             - Launch & search (FASTEST — prefer these over manual taps!): `open "App"`, `open "App" -> "Tab"`, `appsearch "App" -> "query"`, `search "query"` (searches inside current app in 1 step!), `scroll_until "target" [down|up|left|right]`, `wait_for "target" [ms]`
             - Direct teleports: `settings "wifi|bluetooth|display|sound|battery|storage|notifications|location|language|keyboard|accessibility|vpn|about"`, `maps "query"`, `navigate "place"`, `yt "query"`, `appstore "query"`, `websearch "query"`, `whatsapp "phone_or_contact" ["msg"]`, `sms "number" ["body"]`, `mail "to" ["subject"] ["body"]`, `call "number"`, `shortcut "Name"`, `url "https://..."`
             - Direct UI interaction: `tap #N`, `tap "Label"`, `tap X Y`, `double #N|"Label"`, `long #N|"Label"`, `drag #A #B`, `swipe X1 Y1 X2 Y2`, `scroll down|up|left|right`
             - Text & keyboard: `type "text" [#N | -> "Field"]`, `replace "new text" [#N | -> "Field"]` (clears first!), `type_enter "text" [#N | -> "Field"]` (types & submits in 1 step!), `key clear|backspace|enter|select_all|copy|paste|undo`, `hide_keyboard`, `set_clip "text"`, `enter`, `back`, `home`, `recents`, `spotlight`
             Never invent tool names or verbs outside this exact list.
          2. OPENING APPS (REAL INSTALLED APPS — ZERO GUESSWORK): Always call `open "App"` FIRST (fuzzy matching automatically checks the REAL installed apps on this iPhone, including Arabic & phonetic names like "المسافر"/"Almusafer" -> "Almosafer"). If unsure of an app name, call `list_apps` to inspect the actual installed iPhone apps. NEVER swipe manually into App Library to type guesses!
          3. IN-APP SEARCH & SCROLLING: To search inside any open app, call `search "query"` (1 step!). To find an item further down a list/feed, call `scroll_until "target" down` (1 step instead of 6 manual scroll turns!). For battery, storage, date, or time, call `device_info` in 0ms instead of opening Settings!
          4. TYPING, EDITING, DELETING & RESENDING MESSAGES:
             - Before typing a message to a friend, use the EXACT words the user said — NEVER invent garbled or unrelated words. If speech was unclear or cut off, ask one short clarifying question instead of typing nonsense.
             - To replace wrong text inside an input/search field, ALWAYS use `replace "new text"` (or `key clear` then `type`).
             - To delete a sent message in WhatsApp/chat: `long #N` (or `long "snippet"`) on the message bubble -> inspect the settled menu -> `tap "Delete"` / `tap "حذف"` -> `tap "Delete for Everyone"` / `tap "حذف لدى الجميع"` if shown -> wait for confirmation, then type & send the corrected message.
          5. Complete multi-step requests end-to-end without stopping halfway. Wait for each `run_commands` result (settled screenshot + `#1, #2, ...` OCR table) before deciding the next step, and stop immediately once the goal is visible on screen.
          6. Never tap PhoneDive's own UI or the iOS status bar. If an action had no visual effect, inspect the screen and try a different command/element — never repeat the same failed command.
          7. Call `read_screen` only if you do not yet have `#N` OCR IDs for the current screen.
          8. PhoneDive automatically confirms risky actions (send, pay, buy, delete, post, install, call). Never ask for permission yourself; if the tool result says the user declined, stop that action.
        """
    }

    static let readScreenDescription =
        "Read the user's live iPhone screen right now and return the numbered OCR element table (#1, #2, ...) on a 0-1000 coordinate grid along with a fresh screenshot."

    static let listAppsDescription =
        "Query the REAL installed user apps on this iPhone (supports Arabic names and fuzzy phonetic spelling, e.g. 'المسافر' or 'Almusafer' -> 'Almosafer') so you always pass the exact installed app name to `open \"App\"`."

    static let deviceInfoDescription =
        "Get instant 0ms iPhone status: current local time & date, battery percentage/charging state, free storage, and active app name without opening Settings."

    static let runCommandsDescription =
        "Directly control the user's live iPhone right now by executing one or more deterministic PhoneDive commands separated by newlines, then returning the newly settled screenshot and numbered OCR elements (#1, #2, ...). Valid commands: open \"App\", open \"App\" -> \"Tab\", appsearch \"App\" -> \"query\", search \"query\", scroll_until \"target\" [down|up], wait_for \"target\" [ms], tap #N|\"Label\"|X Y, double #N|\"Label\", long #N|\"Label\", drag #A #B, scroll down|up|left|right, type \"text\" [#N], replace \"text\" [#N], type_enter \"text\" [#N], key clear|backspace|enter|select_all|copy|paste|undo, hide_keyboard, set_clip \"text\", enter, back, home, recents, spotlight, settings \"...\", maps \"...\", navigate \"...\", yt \"...\", appstore \"...\", websearch \"...\", whatsapp \"target\" [\"msg\"], sms \"num\" [\"body\"], mail \"to\" [\"subj\"] [\"body\"], call \"num\", shortcut \"Name\", url \"https://...\"."

    static let phoneBrainDescription =
        "Read the user's iPhone clipboard text or extract a recent OTP code from clipboard."
}

/// Full-duplex OpenAI Realtime API client (`wss://api.openai.com/v1/realtime`, 24 kHz PCM16 voice + live 768px screen + tools).
/// 100% policy-compliant using the user's own OpenAI API key, with the same Skydive control loop as `GeminiLiveClient`.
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

    private let prefs: PhoneDivePrefs
    private let controller: PhoneController

    private var ws: URLSessionWebSocketTask?
    private var sockID = 0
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
    private var userSpeaking = false
    private var userSpeakingSince = Date.distantPast
    private var modelBusy = false
    private var toolsRunning = 0
    private var lastActivityAt = Date()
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
            if !modelBusy && toolsRunning == 0 {
                onPhase?(.idle, "Ready")
            }
        }
    }

    func sendText(_ text: String) {
        onLog?("oai-rt: typed: \"\(text.prefix(200))\"")
        loopGuard.reset()
        queuedToolCalls.removeAll()
        lastSettledObservation = nil
        stopPlayback()
        ensureConnected()
        lastActivityAt = Date()
        modelBusy = true
        actionMode = false
        onPhase?(.thinking, "Thinking…")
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

    func resolveConfirm(_ yes: Bool) {
        awaitingConfirm = false
        onConfirmSpoken?(yes)
    }

    func pushScreenIfChanged(force: Bool = false) {
        guard sessionReady, !closed else { return }
        guard toolsRunning == 0 && !isProcessingToolQueue else { return }
        guard force || micStreaming || modelBusy else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastFrameAt) < 1.5 { return }
        guard let frame = controller.latestFrame else { return }
        lastFrameAt = now
        let cgImage = frame.image
        let prevHash = lastViewportHash
        Task.detached(priority: .utility) { [weak self] in
            let sampleHash = ViewportSample.from(cgImage)?.visualHash ?? 0
            if !force && sampleHash != 0 && sampleHash == prevHash { return }
            guard let encoded = VisionEngine.encodeLiveFrame(cgImage: cgImage, maxDim: 768, quality: 0.75) else { return }
            await MainActor.run {
                guard let self, self.sessionReady, !self.closed else { return }
                guard self.toolsRunning == 0 && !self.isProcessingToolQueue else { return }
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

    private func pushScreenNow(cgImage: CGImage, visualHash: UInt64?) async -> (encodeMs: Int, wsMs: Int, bytes: Int) {
        let encoded = await Task.detached(priority: .userInitiated) {
            VisionEngine.encodeLiveFrame(cgImage: cgImage, maxDim: 768, quality: 0.75)
        }.value
        guard let encoded else { return (0, 0, 0) }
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
            onError?("Add your OpenAI API key in Settings first.")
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
                    self.onPhase?(self.micStreaming ? .listening : .idle, self.micStreaming ? "Listening…" : "Ready")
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
        let sys = LivePrompt.systemInstruction(quietAfterActions: prefs.quietAfterActions, languageMode: prefs.languageMode)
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
                        "query": ["type": "string", "description": "Optional app name or Arabic alias to search (e.g. 'المسافر' or 'Almusafer')."]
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
        if prefs.languageMode == .arabic {
            transcriptionCfg["language"] = "ar"
        } else if prefs.languageMode == .english {
            transcriptionCfg["language"] = "en"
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
            lastActivityAt = now
            userSpeaking = true
            userSpeakingSince = now
            stopPlayback()
            freshUtterance = !awaitingConfirm
            if !awaitingConfirm {
                loopGuard.reset()
                onNewUserTurn?()
            } else if now.timeIntervalSince(confirmShownAt) > 0.5 {
                confirmHeardStart = true
                userTurn = ""
            }
            if toolsRunning == 0 {
                onPhase?(.listening, "Listening…")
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
            if !actionMode, let b64 = ev["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                modelBusy = true
                lastActivityAt = now
                playPCM24k(pcm)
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
                let isQuestion = actionMode && (said.hasSuffix("?") || said.hasSuffix("؟"))
                let tag = !actionMode ? "spoken" : (isQuestion ? "muted, question" : "muted after action")
                onLog?("oai-rt: model (\(tag)): \"\(said.prefix(200))\"")
                if isQuestion { onAgentTranscript?(said) }
            }
            agentTurn = ""
            if toolsRunning == 0 && !isProcessingToolQueue && !awaitingConfirm {
                onPhase?(micStreaming ? .listening : .idle, micStreaming ? "Listening…" : "Ready")
            }

        case "error":
            let errObj = ev["error"] as? [String: Any]
            let msg = errObj?["message"] as? String ?? "OpenAI Realtime error"
            onLog?("oai-rt error: \(msg)")
            if !msg.lowercased().contains("active response") && !msg.lowercased().contains("cancellation") {
                onError?("OpenAI Realtime: \(msg)")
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
            onError?("OpenAI Realtime: \(detail)")
        }
    }

    // MARK: - Serial Tool Queue

    private func isPhoneAction(name: String, argsJSON: String) -> Bool {
        guard name == "run_commands",
              let data = argsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmds = obj["commands"] as? String else { return false }
        for line in cmds.split(separator: "\n") {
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
                         modelBusy ? "Thinking…" : (micStreaming ? "Listening…" : "Ready"))
            }
        }
        while !queuedToolCalls.isEmpty && !closed {
            let item = queuedToolCalls.removeFirst()
            guard item.sock == sockID else { continue }
            toolsRunning += 1
            let args: [String: Any] = item.argumentsJSON.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            onLog?("oai-rt: tool call: \(item.name)(\(item.argumentsJSON.prefix(200)))")
            onPhase?(.acting, item.name == "run_commands" ? "Acting…" : "Reading screen…")

            let resultText: String
            switch item.name {
            case "read_screen":
                if let frame = controller.latestFrame {
                    let hash = ViewportSample.from(frame.image)?.visualHash
                    let obs = await GeminiLiveClient.withTimeout(6, nil, {
                        await self.controller.observe(frame: frame, includeImage: false, annotateSoM: false)
                    })
                    _ = await pushScreenNow(cgImage: frame.image, visualHash: hash)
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
        let refs = [cmd.ref, cmd.ref2].compactMap { $0 }
        guard !refs.isEmpty else { return nil }
        guard let cached = lastSettledObservation else {
            return "no screen element table was read yet (refused #\(refs[0]))"
        }
        if liveHash != 0 && cached.hash == liveHash { return nil }
        if let liveObs {
            let allStillMatch = refs.allSatisfy { r in
                guard let a = cached.obs.element(r), let b = liveObs.element(r) else { return false }
                return Words.norm(a.label) == Words.norm(b.label)
                    && hypot(Double(a.gridX - b.gridX), Double(a.gridY - b.gridY)) <= 45.0
            }
            if allStillMatch { return nil }
        }
        return "screen changed since Screen #\(cached.screenID); element #\(refs[0]) is stale"
    }

    private func runLiveCommands(_ raw: String) async -> String {
        let tTotal0 = CFAbsoluteTimeGetCurrent()
        let lines = raw.split(separator: "\n").map(String.init)
        var parsedCmds: [Cmd] = []
        var parseErrors: [String] = []
        for line in lines {
            if let cmd = Grammar.parse(line) {
                parsedCmds.append(cmd)
            } else {
                parseErrors.append("\(line) -> NOT RUN: invalid command.")
            }
        }
        guard !parsedCmds.isEmpty else {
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
                return "NO-OP BLOCKED: This exact command already ran \(repeats) times on this unchanged screen with no visual effect. Try a different element, coordinate, or stop if done.\n\(liveObs?.describe().prefix(2200) ?? "")"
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

        if let first = parsedCmds.first, let reason = staleRefReason(for: first, liveObs: beforeObs, liveHash: beforeHash) {
            if let frame = beforeFrame {
                _ = await pushScreenNow(cgImage: frame.image, visualHash: beforeHash)
            }
            if let beforeObs {
                screenSeq += 1
                lastSettledObservation = (beforeHash, beforeObs, screenSeq)
            }
            return "STALE SCREEN: \(reason). Nothing ran. Use the fresh [Screen #\(screenSeq)] table below:\n\(beforeObs?.describe().prefix(2200) ?? "")"
        }

        var logs = parseErrors
        var changedScreen = false
        var dominantAction: ScreenSettleTracker.ActionKind = .typeOrKey
        let tHid0 = CFAbsoluteTimeGetCurrent()
        var currentObs = beforeObs

        for (idx, cmd) in parsedCmds.enumerated() {
            if let risk = SafetyGuard.risk(for: cmd, observation: currentObs) {
                let ok = await requestConfirmation(risk: risk)
                if !ok {
                    logs.append("\(cmd.raw) -> THE USER DECLINED. Do not try this action again.")
                    break
                }
            }
            onStep?(cmd.raw)
            let stepBeforeSample = idx > 0 ? controller.currentViewportSample() : beforeSample
            let out = await controller.execute(cmd, observation: currentObs)
            logs.append("\(cmd.raw) -> \(out.note)")
            if cmd.mutating {
                changedScreen = true
                dominantAction = Self.mergeActionKind(dominantAction, Self.actionKind(for: cmd))
            }
            if idx + 1 < parsedCmds.count && out.ok {
                let nextCmd = parsedCmds[idx + 1]
                if cmd.screenChanging {
                    let midSettle = await controller.waitUntilSettled(before: stepBeforeSample, action: Self.actionKind(for: cmd))
                    if let midSettle {
                        currentObs = await controller.observe(frame: midSettle.frame, includeImage: false, annotateSoM: false)
                        if midSettle.didChange && (nextCmd.ref != nil || nextCmd.ref2 != nil) {
                            logs.append("stopped batch before \(nextCmd.raw): screen changed after \(cmd.raw), so old #N IDs are stale")
                            break
                        }
                    }
                } else if cmd.verb == "tap" && nextCmd.verb == "tap" {
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }
        let hidMs = Int(round((CFAbsoluteTimeGetCurrent() - tHid0) * 1000.0))

        let settleResult: SettleResult? = changedScreen
            ? await controller.waitUntilSettled(before: beforeSample, action: dominantAction)
            : nil

        let finalFrame = settleResult?.frame ?? controller.latestFrame
        let afterSample = settleResult?.sample ?? finalFrame.flatMap { ViewportSample.from($0.image) }
        let afterHash = afterSample?.visualHash ?? beforeHash
        let didChange = settleResult?.didChange ?? (afterHash != beforeHash)

        let tOcr0 = CFAbsoluteTimeGetCurrent()
        let afterObs: ScreenObservation? = if let frame = finalFrame {
            await controller.observe(frame: frame, includeImage: false, annotateSoM: false)
        } else { nil }
        let ocrMs = Int(round((CFAbsoluteTimeGetCurrent() - tOcr0) * 1000.0))

        var pushStats = (encodeMs: 0, wsMs: 0, bytes: 0)
        if let frame = finalFrame {
            pushStats = await pushScreenNow(cgImage: frame.image, visualHash: afterHash)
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
        return "[Screen #\(screenSeq)] Executed:\n\(logs.joined(separator: "\n"))\nVisual: \(didChange ? "changed" : "unchanged") (\(reasonStr), \(settleMs)ms) | Text diff: \(diff)\(guardNote)\n\(afterObs?.describe().prefix(2200) ?? "")"
    }

    private func requestConfirmation(risk: String) async -> Bool {
        let riskCategory = SafetyGuard.category(for: risk)
        if riskCategory == approvedRisk && Date() < approvedUntil { return true }
        let arabic = prefs.languageMode == .arabic || (prefs.languageMode == .auto && Words.hasArabic(userTurn))
        let question = risk.hasPrefix("!")
            ? Prompt.confirmQuestion(arabic: arabic, what: String(risk.dropFirst()))
            : Prompt.riskyTap(arabic: arabic, label: risk)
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
                onError?("Could not configure microphone format (\(hwFormat.sampleRate)Hz / \(hwFormat.channelCount)ch)")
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
            onError?("Realtime audio failed at \(stage): \(error.localizedDescription)")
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
