import AVFoundation
import NaturalLanguage
import Foundation
import Speech

/// Strictly `nonisolated` CoreAudio / Speech callback helpers so Swift 6 NEVER inserts
/// a `@MainActor` `dispatch_assert_queue` trap on CoreAudio's `RealtimeMessenger.mServiceQueue`!
enum AudioTapBridge {
    /// Installs a mono Int16 PCM capture tap at the requested sample rate (16 kHz or 24 kHz) completely off the MainActor.
    nonisolated static func installPCMTap(
        sampleRate: Double,
        on input: AVAudioInputNode,
        hwFormat: AVAudioFormat,
        onChunk: @escaping @Sendable (Data, Float) -> Void
    ) -> Bool {
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else { return false }
        guard let targetFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFmt) else {
            return false
        }

        input.removeTap(onBus: 0)
        let bufferFrames = AVAudioFrameCount(max(1024, Int(hwFormat.sampleRate * 0.1)))
        input.installTap(onBus: 0, bufferSize: bufferFrames, format: hwFormat) { buffer, _ in
            let ratio = sampleRate / hwFormat.sampleRate
            let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: cap) else { return }
            var err: NSError?
            var consumed = false
            converter.convert(to: outBuf, error: &err) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard err == nil, outBuf.frameLength > 0, let ch = outBuf.int16ChannelData else { return }
            let count = Int(outBuf.frameLength)
            let data = Data(bytes: ch[0], count: count * 2)
            var sumSq = 0.0
            for i in 0..<count {
                let s = Double(ch[0][i]) / 32768.0
                sumSq += s * s
            }
            let rms = Float(sqrt(sumSq / Double(max(1, count))))
            onChunk(data, rms)
        }
        return true
    }

    /// Installs a 16 kHz mono Int16 PCM capture tap completely off the MainActor.
    nonisolated static func installPCM16kTap(
        on input: AVAudioInputNode,
        hwFormat: AVAudioFormat,
        onChunk: @escaping @Sendable (Data, Float) -> Void
    ) -> Bool {
        installPCMTap(sampleRate: 16000, on: input, hwFormat: hwFormat, onChunk: onChunk)
    }

    /// Installs an Apple Speech recognizer audio tap completely off the MainActor.
    nonisolated static func installSpeechTap(
        on input: AVAudioInputNode,
        hwFormat: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest,
        onRms: @escaping @Sendable (Float) -> Void
    ) -> Bool {
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else { return false }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { buf, _ in
            request.append(buf)
            var rms: Float = 0
            if let ch = buf.floatChannelData {
                let n = Int(buf.frameLength)
                if n > 0 {
                    var sum: Float = 0
                    for i in 0..<n { let s = ch[0][i]; sum += s * s }
                    rms = sqrt(sum / Float(n))
                }
            }
            onRms(rms)
        }
        return true
    }

    /// Starts an `SFSpeechRecognitionTask` with a strictly `nonisolated` callback.
    nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let txt = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                onUpdate(txt, result.isFinal, nil)
            } else if let error {
                onUpdate(nil, false, error.localizedDescription)
            }
        }
    }
}

/// Streaming bilingual Speech-to-Text (`gemini-transcribe-live-1` + Apple `SFSpeechRecognizer` fallback)
/// with adaptive noise-floor VAD, 450ms pre-roll, handshake outbox, seamless continuous/follow-up listening,
/// configurable end-of-speech pause (default 1.2s), and WAV debug ring buffer in `Documents/stt/`.
@MainActor
final class SpeechTranscriber {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onRms: ((Float) -> Void)?
    var onAutoSleep: (() -> Void)?
    var onError: ((String) -> Void)?

    private let prefs: PhoneDivePrefs
    private var audioEngine: AVAudioEngine?
    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var idleTimerTask: Task<Void, Never>?
    private var finalizeTimerTask: Task<Void, Never>?
    private var sfTask: SFSpeechRecognitionTask?
    private var sfRequest: SFSpeechAudioBufferRecognitionRequest?
    private(set) var listening = false

    private var continuousMode = false
    private var followUpWindowSec: Int? = nil
    private var paused = false

    // Gemini Live STT state
    private var sockID = 0
    private var setupReady = false
    private var outbox: [String] = []
    private var preRoll: [Data] = []
    private var noiseFloor: Float = 0.006
    private var speechRunFrames = 0
    private var heardSpeech = false
    private var lastSpeechAt = Date()
    private var waitingSince = Date()
    private var transcriptBuffer = ""
    /// The newest interim text. It is the fallback when the final text does not arrive in time.
    private var interimText = ""
    /// Loud frames that arrive while the app waits for the final text of the sentence before.
    private var loudFramesWhileFinalizing = 0
    /// The user already speaks the next sentence, so capture it from the pre-roll.
    private var carrySpeech = false
    private var recordedPCM = Data()
    private var finalized = false
    private var reconnectFailures = 0
    // Audio health watchdog: detects iOS digital-silence route glitches and restarts once.
    private var audioFramesSeen = 0
    private var audioSignalSeen = false
    private var audioRecovered = false

    init(prefs: PhoneDivePrefs) {
        self.prefs = prefs
    }

    /// Starts listening.
    /// - `continuous`: keeps the microphone and WebSocket warm across utterances (Hands-Free mode).
    /// - `followUpSeconds`: when set and no speech begins within this window, auto-sleeps cleanly (Smart PTT follow-up).
    func start(continuous: Bool = false, followUpSeconds: Int? = nil) {
        let reuseWarm = listening && continuousMode == continuous && wsTask != nil && audioEngine?.isRunning == true
        continuousMode = continuous
        followUpWindowSec = followUpSeconds
        paused = false
        if reuseWarm {
            waitingSince = Date()
            armIdleSleepTimerIfNeeded()
            return
        }
        stop()
        continuousMode = continuous
        followUpWindowSec = followUpSeconds
        paused = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard granted else {
                self.onError?(L10n.t("error.mic_denied"))
                return
            }
            let useGemini = self.prefs.sttEngine == .gemini && !self.prefs.geminiKey.isEmpty
            if useGemini {
                self.startGeminiTranscribe()
            } else {
                self.startAppleSpeech()
            }
        }
    }

    /// Temporarily mutes audio dispatch (e.g. while TTS speaks) without tearing down the audio engine.
    func setPaused(_ isPaused: Bool) {
        paused = isPaused
        if !isPaused && listening {
            waitingSince = Date()
            armIdleSleepTimerIfNeeded()
        }
    }

    func stop() {
        listening = false
        sockID += 1
        setupReady = false
        outbox.removeAll()
        preRoll.removeAll()
        idleTimerTask?.cancel(); idleTimerTask = nil
        finalizeTimerTask?.cancel(); finalizeTimerTask = nil
        receiveTask?.cancel(); receiveTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil); wsTask = nil
        sfRequest?.endAudio(); sfRequest = nil
        sfTask?.cancel(); sfTask = nil
        if let eng = audioEngine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
        audioEngine = nil
    }

    private func armIdleSleepTimerIfNeeded() {
        idleTimerTask?.cancel()
        idleTimerTask = nil
        guard !continuousMode, let sec = followUpWindowSec, sec > 0 else { return }
        idleTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(sec))
            guard let self, self.listening, !self.heardSpeech, !self.continuousMode else { return }
            self.stop()
            self.onAutoSleep?()
        }
    }

    private func resetUtteranceState() {
        heardSpeech = false
        finalized = false
        speechRunFrames = 0
        transcriptBuffer = ""
        interimText = ""
        carrySpeech = loudFramesWhileFinalizing >= 2
        loudFramesWhileFinalizing = 0
        if !carrySpeech, preRoll.count > 5 { preRoll.removeFirst(preRoll.count - 5) }
        recordedPCM.removeAll(keepingCapacity: true)
        lastSpeechAt = Date()
        waitingSince = Date()
        finalizeTimerTask?.cancel()
        finalizeTimerTask = nil
    }

    // MARK: - Gemini Transcribe Live (`gemini-transcribe-live-1`)

    private func startGeminiTranscribe() {
        guard !prefs.geminiKey.isEmpty else {
            startAppleSpeech()
            return
        }
        listening = true
        noiseFloor = 0.006
        reconnectFailures = 0
        audioFramesSeen = 0
        audioSignalSeen = false
        audioRecovered = false
        resetUtteranceState()
        preRoll.removeAll(keepingCapacity: true)
        armIdleSleepTimerIfNeeded()
        openGeminiSocket()

        startMicEngine { [weak self] pcmData, rms in
            guard let self, self.listening else { return }
            self.onRms?(rms)
            self.audioFramesSeen += 1
            if rms > 0.0001 { self.audioSignalSeen = true }
            if !self.paused && !self.audioSignalSeen && !self.audioRecovered && self.audioFramesSeen >= 20 {
                self.audioRecovered = true
                self.audioFramesSeen = 0
                DiagnosticsLog.shared.write("voice: digital silence detected after 20 frames — restarting audio engine once")
                self.restartMicEngineForGemini()
                return
            }
            if self.paused { return }

            let now = Date()
            let startThreshold = max(0.014, self.noiseFloor * 2.6)
            if self.finalized {
                // Keep the sound: the user can start the next sentence before the final text arrives.
                self.preRoll.append(pcmData)
                if self.preRoll.count > 30 { self.preRoll.removeFirst() }
                if rms >= startThreshold { self.loudFramesWhileFinalizing += 1 }
                return
            }
            let keepThreshold = max(0.010, self.noiseFloor * 1.9)

            if !self.heardSpeech {
                // Track ambient noise floor smoothly while waiting for speech.
                if rms < startThreshold {
                    self.noiseFloor = min(0.030, max(0.004, self.noiseFloor * 0.92 + rms * 0.08))
                }
                self.preRoll.append(pcmData)
                if self.preRoll.count > 5 { self.preRoll.removeFirst() }

                if rms >= startThreshold {
                    self.speechRunFrames += 1
                } else {
                    self.speechRunFrames = 0
                }
                if self.speechRunFrames >= 2 || self.carrySpeech {
                    self.carrySpeech = false
                    self.heardSpeech = true
                    self.lastSpeechAt = now
                    self.idleTimerTask?.cancel(); self.idleTimerTask = nil
                    if self.wsTask == nil { self.openGeminiSocket() }
                    self.sendGeminiJSON(["realtimeInput": ["activityStart": [:]]])
                    for chunk in self.preRoll {
                        self.recordedPCM.append(chunk)
                        self.sendGeminiJSON([
                            "realtimeInput": [
                                "audio": ["mimeType": "audio/pcm;rate=16000", "data": chunk.base64EncodedString()]
                            ]
                        ])
                    }
                    self.preRoll.removeAll(keepingCapacity: true)
                }
                return
            }

            // Actively capturing an utterance
            self.recordedPCM.append(pcmData)
            if rms >= keepThreshold {
                self.lastSpeechAt = now
            }
            self.sendGeminiJSON([
                "realtimeInput": [
                    "audio": ["mimeType": "audio/pcm;rate=16000", "data": pcmData.base64EncodedString()]
                ]
            ])

            let silenceMs = now.timeIntervalSince(self.lastSpeechAt) * 1000.0
            if silenceMs >= Double(self.prefs.pauseMs) {
                self.finalized = true
                self.saveDebugWav(self.recordedPCM)
                self.sendGeminiJSON(["realtimeInput": ["activityEnd": [:]]])
                self.finalizeTimerTask?.cancel()
                self.finalizeTimerTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard let self, !Task.isCancelled, self.listening, self.finalized else { return }
                    if self.transcriptBuffer.isEmpty {
                        // The final text is late. A request that waits is better than a request that is lost.
                        try? await Task.sleep(for: .milliseconds(1600))
                        guard !Task.isCancelled, self.listening, self.finalized else { return }
                    }
                    self.completeGeminiUtterance()
                }
            }
        }
    }

    private func openGeminiSocket() {
        let key = prefs.geminiKey
        let model = prefs.sttModel
        guard let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(key)") else {
            startAppleSpeech()
            return
        }
        sockID += 1
        let id = sockID
        setupReady = false
        outbox.removeAll()
        receiveTask?.cancel()
        wsTask?.cancel(with: .normalClosure, reason: nil)

        let ws = URLSession.shared.webSocketTask(with: url)
        wsTask = ws
        ws.resume()

        // Manual activity detection so PhoneDive enforces the user's exact pauseMs (default 1.2s)!
        let vocab = Array(Set(AppCatalog.entries.map(\.canonical) + AppCatalog.searchAliases.map(\.canonical))).sorted()
        let setup: [String: Any] = [
            "setup": [
                "model": "models/\(model)",
                "generationConfig": ["responseModalities": ["TEXT"]],
                "realtimeInputConfig": [
                    "automaticActivityDetection": ["disabled": true]
                ],
                "inputAudioTranscription": [
                    "customVocabulary": vocab
                ]
            ]
        ]
        sendRaw(setup, on: ws)

        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.listening && id == self.sockID {
                do {
                    let msg = try await ws.receive()
                    let raw: String
                    switch msg {
                    case .string(let s): raw = s
                    case .data(let d): raw = String(data: d, encoding: .utf8) ?? ""
                    @unknown default: continue
                    }
                    self.handleGeminiMessage(raw, sock: id)
                } catch {
                    guard self.listening && id == self.sockID else { return }
                    if self.finalized && !self.transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.completeGeminiUtterance()
                    }
                    // If idle in continuous mode (Google closes idle sockets after ~120s), reconnect cleanly!
                    if self.continuousMode && !self.heardSpeech && self.reconnectFailures < 3 {
                        self.reconnectFailures += 1
                        self.wsTask = nil
                        self.setupReady = false
                        try? await Task.sleep(for: .milliseconds(400))
                        if self.listening && self.continuousMode { self.openGeminiSocket() }
                    } else if self.listening && !self.finalized {
                        self.stop()
                        self.startAppleSpeech()
                    }
                    return
                }
            }
        }
    }

    private func sendGeminiJSON(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        if setupReady, let ws = wsTask {
            ws.send(.string(str)) { _ in }
        } else {
            outbox.append(str)
            if outbox.count > 120 { outbox.removeFirst() }
        }
    }

    private func sendRaw(_ dict: [String: Any], on ws: URLSessionWebSocketTask) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(str)) { _ in }
    }

    nonisolated private static let noiseLabels: Set<String> = [
        "small noise", "noise", "background noise", "static", "silence", "inaudible", "unintelligible",
        "music", "applause", "cough", "coughing", "sigh", "breathing", "laughter", "clicking"
    ]

    /// Drops non-speech Gemini STT sound descriptions (e.g. "[music]", "(background noise)", "small noise").
    nonisolated static func cleanSttNoiseLabel(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        if (t.hasPrefix("[") && t.hasSuffix("]")) || (t.hasPrefix("(") && t.hasSuffix(")")) {
            let inner = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if noiseLabels.contains(inner) || inner.contains("noise") || inner.contains("music") || inner.contains("silence") {
                return ""
            }
        }
        let lower = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        if noiseLabels.contains(lower) { return "" }
        return t
    }

    private func completeGeminiUtterance() {
        finalizeTimerTask?.cancel()
        finalizeTimerTask = nil
        let final = transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalText = Self.cleanSttNoiseLabel(final.isEmpty ? interimText : final)
        DiagnosticsLog.shared.write("stt final: \"\(finalText)\"\(final.isEmpty ? " (no final text, interim used)" : "")")
        if finalText.isEmpty {
            // Don't prematurely shut off the mic on a brief background noise/click while follow-up time remains.
            if continuousMode {
                resetUtteranceState()
                return
            }
            if let window = followUpWindowSec, Date().timeIntervalSince(waitingSince) < Double(window) {
                heardSpeech = false
                finalized = false
                speechRunFrames = 0
                transcriptBuffer = ""
                recordedPCM.removeAll(keepingCapacity: true)
                armIdleSleepTimerIfNeeded()
                return
            }
            stop()
            onAutoSleep?()
            return
        }
        if continuousMode {
            // Keep AVAudioEngine & WebSocket warm for zero-gap next utterance!
            resetUtteranceState()
        } else {
            stop()
        }
        onFinal?(finalText)
    }

    private func handleGeminiMessage(_ raw: String, sock: Int) {
        guard sock == sockID,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if obj["setupComplete"] != nil {
            setupReady = true
            reconnectFailures = 0
            if let ws = wsTask {
                for msg in outbox { ws.send(.string(msg)) { _ in } }
                outbox.removeAll()
            }
            return
        }
        guard let sc = obj["serverContent"] as? [String: Any] else { return }
        if let interim = sc["interimInputTranscription"] as? [String: Any],
           let text = interim["text"] as? String, !text.isEmpty {
            interimText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            onPartial?(interimText)
        }
        if let input = sc["inputTranscription"] as? [String: Any],
           let text = input["text"] as? String, !text.isEmpty {
            transcriptBuffer += text
            let clean = transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { onPartial?(clean) }
        }
        let done = (sc["turnComplete"] as? Bool) == true || (sc["generationComplete"] as? Bool) == true
        if done && finalized {
            completeGeminiUtterance()
        }
    }

    // MARK: - Apple On-Device Speech Fallback (`SFSpeechRecognizer`)

    private func startAppleSpeech() {
        let localeId = VoiceLanguages.bcp47Locale(for: prefs.languageMode, fallback: prefs.primaryLanguage)
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            onError?(L10n.t("voice.err_recognizer"))
            return
        }
        listening = true
        noiseFloor = 0.006
        resetUtteranceState()
        armIdleSleepTimerIfNeeded()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // Improve mixed Arabic-English recognition by biasing common app & tech nouns (Action #2).
        request.contextualStrings = [
            "PhoneDive", "WhatsApp", "YouTube", "Instagram", "Spotify", "Safari", "Freeform",
            "Notes", "Maps", "Settings", "Calculator", "App Store", "Gmail", "ChatGPT",
            "Gemini", "Claude", "DeepSeek", "OpenRouter", "Wi-Fi", "Bluetooth", "Screenshot"
        ]
        sfRequest = request

        sfTask = AudioTapBridge.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errMsg in
            Task { @MainActor [weak self] in
                guard let self, self.listening else { return }
                if let txt = text {
                    if !txt.isEmpty {
                        self.transcriptBuffer = txt
                        self.heardSpeech = true
                        self.lastSpeechAt = Date()
                        self.idleTimerTask?.cancel(); self.idleTimerTask = nil
                        self.onPartial?(txt)
                    }
                    if isFinal && !self.finalized {
                        self.finalized = true
                        let keepGoing = self.continuousMode
                        self.stop()
                        if !txt.isEmpty { self.onFinal?(txt) }
                        if keepGoing { self.start(continuous: true, followUpSeconds: nil) }
                    }
                } else if let errMsg, !self.finalized {
                    let keepGoing = self.continuousMode
                    self.stop()
                    if keepGoing {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(350))
                            self?.start(continuous: true, followUpSeconds: nil)
                        }
                    } else {
                        self.onError?(errMsg)
                    }
                }
            }
        }

        let engine = AVAudioEngine()
        audioEngine = engine
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playAndRecord || session.mode != .voiceChat { try session.setCategory(.playAndRecord, mode: .voiceChat, options: BackgroundKeepAlive.voiceOptions) }
            try session.setActive(true)
            let input = engine.inputNode
            let fmt = input.outputFormat(forBus: 0)
            let ok = AudioTapBridge.installSpeechTap(on: input, hwFormat: fmt, request: request) { [weak self] rms in
                Task { @MainActor [weak self] in
                    guard let self, self.listening, !self.finalized, !self.paused else { return }
                    self.onRms?(rms)
                    let startThreshold = max(0.014, self.noiseFloor * 2.6)
                    if !self.heardSpeech && rms < startThreshold {
                        self.noiseFloor = min(0.030, max(0.004, self.noiseFloor * 0.92 + rms * 0.08))
                    }
                    if rms >= startThreshold {
                        self.heardSpeech = true
                        self.lastSpeechAt = Date()
                        self.idleTimerTask?.cancel(); self.idleTimerTask = nil
                    }
                    let silenceMs = Date().timeIntervalSince(self.lastSpeechAt) * 1000.0
                    if self.heardSpeech && silenceMs >= Double(self.prefs.pauseMs) && !self.transcriptBuffer.isEmpty {
                        self.finalized = true
                        let final = self.transcriptBuffer
                        let keepGoing = self.continuousMode
                        self.stop()
                        self.onFinal?(final)
                        if keepGoing { self.start(continuous: true, followUpSeconds: nil) }
                    }
                }
            }
            guard ok else { stop(); onError?(L10n.t("voice.err_format")); return }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            onError?(L10n.f("voice.err_mic_failed", error.localizedDescription))
        }
    }

    private var geminiChunkHandler: (@MainActor (Data, Float) -> Void)?

    private func restartMicEngineForGemini() {
        if let eng = audioEngine {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
        audioEngine = nil
        if let handler = geminiChunkHandler {
            startMicEngine(onChunk: handler)
        }
    }

    private func startMicEngine(onChunk: @escaping @MainActor (Data, Float) -> Void) {
        geminiChunkHandler = onChunk
        let engine = AVAudioEngine()
        audioEngine = engine
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playAndRecord || session.mode != .voiceChat { try session.setCategory(.playAndRecord, mode: .voiceChat, options: BackgroundKeepAlive.voiceOptions) }
            try? session.setPreferredSampleRate(16000)
            try session.setActive(true)
            let input = engine.inputNode
            try? input.setVoiceProcessingEnabled(true)
            let hwFormat = input.outputFormat(forBus: 0)
            let ok = AudioTapBridge.installPCM16kTap(on: input, hwFormat: hwFormat) { data, rms in
                Task { @MainActor in onChunk(data, rms) }
            }
            guard ok else {
                stop()
                onError?(L10n.t("voice.err_converter"))
                return
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            onError?(L10n.f("voice.err_mic_start", error.localizedDescription))
        }
    }

    /// Saves the last voice clips for tests. A public build never saves the voice of the user.
    private func saveDebugWav(_ pcm: Data) {
        #if DEBUG
        guard !pcm.isEmpty else { return }
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stt")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var wav = Data()
        let dataLen = UInt32(pcm.count)
        let chunkSize = UInt32(36 + pcm.count)
        wav.append(contentsOf: "RIFF".utf8)
        wav.append(withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt32(16000).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt32(32000).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(2).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(16).littleEndian) { Data($0) })
        wav.append(contentsOf: "data".utf8)
        wav.append(withUnsafeBytes(of: dataLen.littleEndian) { Data($0) })
        wav.append(pcm)
        let file = dir.appendingPathComponent("utt-\(Int(Date().timeIntervalSince1970)).wav")
        try? wav.write(to: file)
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])
            .sorted(by: { $0.lastPathComponent > $1.lastPathComponent }), files.count > 10 {
            for old in files.dropFirst(10) { try? FileManager.default.removeItem(at: old) }
        }
        #endif
    }
}

/// Bilingual natural TTS engine: `off` | `neural` (Paradee-8M) | `gemini_tts` | `system` (`AVSpeechSynthesizer`).
@MainActor
final class SpeechSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    var onFinished: (() -> Void)?
    private let prefs: PhoneDivePrefs
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var playTask: Task<Void, Never>?
    private var speechGeneration: UInt64 = 0
    private var activeSystemUtteranceID: ObjectIdentifier?
    private(set) var speaking = false

    init(prefs: PhoneDivePrefs) {
        self.prefs = prefs
        super.init()
        synth.delegate = self
    }

    /// Speaks a brief local system cue (0ms offline, never touches AVAudioSession category so Live mic stays uninterrupted).
    func speakCue(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speakSystem(trimmed, trackCompletion: false)
    }

    func speak(_ text: String, force: Bool = false) {
        let mode = prefs.ttsMode
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (force || mode != .off), !trimmed.isEmpty else { return }
        stop()
        speechGeneration &+= 1
        let gen = speechGeneration
        speaking = true

        if mode == .neural {
            if NeuralReplyVoice.shared.state == .none {
                NeuralReplyVoice.shared.prepareDownload()
            }
            let lang = String(voiceLocale(for: trimmed).prefix { $0 != "-" })
            if NeuralReplyVoice.shared.canSpeak(language: lang) {
                playTask = Task { [weak self] in
                    guard let self else { return }
                    let ok = await self.speakNeural(trimmed, language: lang)
                    guard !Task.isCancelled, self.speechGeneration == gen else { return }
                    if !ok {
                        self.speakSystem(trimmed, trackCompletion: true)
                    } else {
                        self.speaking = false
                        self.onFinished?()
                    }
                }
                return
            }
        }

        let useGemini = (mode == .gemini || (force && mode != .neural && !prefs.geminiKey.isEmpty)) && !prefs.geminiKey.isEmpty
        if useGemini {
            playTask = Task { [weak self] in
                guard let self else { return }
                let ok = await self.speakGemini(trimmed)
                guard !Task.isCancelled, self.speechGeneration == gen else { return }
                if !ok {
                    self.speakSystem(trimmed, trackCompletion: true)
                } else {
                    self.speaking = false
                    self.onFinished?()
                }
            }
        } else {
            speakSystem(trimmed, trackCompletion: true)
        }
    }

    func stop() {
        speechGeneration &+= 1
        activeSystemUtteranceID = nil
        playTask?.cancel(); playTask = nil
        player?.stop(); player = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speaking = false
    }

    /// The voice locale for a text. A chosen language wins. In Auto mode the script of the text decides.
    private func voiceLocale(for text: String) -> String {
        let chosen = VoiceLanguages.normalize(prefs.languageMode)
        if chosen != VoiceLanguages.autoCode {
            let locale = VoiceLanguages.bcp47Locale(for: chosen, fallback: prefs.primaryLanguage)
            // Arabic text in a non-Arabic mode still needs an Arabic voice.
            if Words.hasArabic(text) && !locale.hasPrefix("ar") { return "ar-SA" }
            return locale
        }
        if Words.hasArabic(text) { return "ar-SA" }
        if let code = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue {
            return VoiceLanguages.bcp47Locale(for: code, fallback: prefs.primaryLanguage)
        }
        return prefs.primaryLanguage
    }

    private func speakSystem(_ text: String, trackCompletion: Bool) {
        let utt = AVSpeechUtterance(string: text)
        utt.voice = AVSpeechSynthesisVoice(language: voiceLocale(for: text))
        utt.rate = 0.52
        activeSystemUtteranceID = trackCompletion ? ObjectIdentifier(utt) : nil
        synth.speak(utt)
    }

    private func speakNeural(_ text: String, language: String) async -> Bool {
        guard let samples = await NeuralReplyVoice.shared.synthesize(text: text, language: language),
              !samples.isEmpty,
              !Task.isCancelled else { return false }
        let pcm = PCMFormatConverter.float32ToInt16LE(samples)
        return await playWAVData(wrapPCM24kAsWAV(pcm))
    }

    private func speakGemini(_ text: String) async -> Bool {
        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/\(prefs.geminiTtsModel):generateContent?key=\(prefs.geminiKey)"
        guard let url = URL(string: urlStr) else { return false }
        let body: [String: Any] = [
            "contents": [["parts": [["text": text]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": prefs.geminiVoice]]]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cands = obj["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.first?["inlineData"] as? [String: Any],
              let b64 = inline["data"] as? String,
              let pcm = Data(base64Encoded: b64) else { return false }
        return await playWAVData(wrapPCM24kAsWAV(pcm))
    }

    private func playWAVData(_ wav: Data) async -> Bool {
        guard !Task.isCancelled else { return false }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: wav)
            player = p
            p.play()
            while p.isPlaying && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
            }
            if Task.isCancelled {
                p.stop()
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private func wrapPCM24kAsWAV(_ raw: Data) -> Data {
        if raw.count > 44 && raw.prefix(4) == Data("RIFF".utf8) { return raw }
        var wav = Data()
        let dataLen = UInt32(raw.count)
        let chunkSize = UInt32(36 + raw.count)
        wav.append(contentsOf: "RIFF".utf8)
        wav.append(withUnsafeBytes(of: chunkSize.littleEndian) { Data($0) })
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(withUnsafeBytes(of: UInt32(16).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(1).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt32(24000).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt32(48000).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(2).littleEndian) { Data($0) })
        wav.append(withUnsafeBytes(of: UInt16(16).littleEndian) { Data($0) })
        wav.append(contentsOf: "data".utf8)
        wav.append(withUnsafeBytes(of: dataLen.littleEndian) { Data($0) })
        wav.append(raw)
        return wav
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.activeSystemUtteranceID == finishedID else { return }
            self.activeSystemUtteranceID = nil
            self.speaking = false
            self.onFinished?()
        }
    }
}
