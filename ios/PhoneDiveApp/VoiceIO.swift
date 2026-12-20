import AVFoundation
import Foundation
import Speech

/// Strictly `nonisolated` CoreAudio / Speech callback helpers so Swift 6 NEVER inserts
/// a `@MainActor` `dispatch_assert_queue` trap on CoreAudio's `RealtimeMessenger.mServiceQueue`!
enum AudioTapBridge {
    /// Installs a 16 kHz mono Int16 PCM capture tap completely off the MainActor.
    nonisolated static func installPCM16kTap(
        on input: AVAudioInputNode,
        hwFormat: AVAudioFormat,
        onChunk: @escaping @Sendable (Data, Float) -> Void
    ) -> Bool {
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else { return false }
        guard let targetFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFmt) else {
            return false
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1600, format: hwFormat) { buffer, _ in
            let ratio = 16000.0 / hwFormat.sampleRate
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
/// with configurable end-of-speech pause (default 1.2s) and WAV recording ring buffer in `Documents/stt/`.
@MainActor
final class SpeechTranscriber {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onRms: ((Float) -> Void)?
    var onError: ((String) -> Void)?

    private let prefs: PhoneDivePrefs
    private var audioEngine: AVAudioEngine?
    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var sfTask: SFSpeechRecognitionTask?
    private var sfRequest: SFSpeechAudioBufferRecognitionRequest?
    private(set) var listening = false

    private var heardSpeech = false
    private var lastSpeechAt = Date()
    private var transcriptBuffer = ""
    private var recordedPCM = Data()
    private var finalized = false

    init(prefs: PhoneDivePrefs) {
        self.prefs = prefs
    }

    func start() {
        stop()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard granted else {
                self.onError?("Microphone permission denied. Allow mic access in Settings → PhoneDive.")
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

    func stop() {
        listening = false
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

    // MARK: - Gemini Transcribe Live (`gemini-transcribe-live-1`)

    private func startGeminiTranscribe() {
        let key = prefs.geminiKey
        let model = prefs.sttModel
        guard let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(key)") else {
            startAppleSpeech()
            return
        }
        listening = true
        heardSpeech = false
        finalized = false
        transcriptBuffer = ""
        recordedPCM.removeAll(keepingCapacity: true)
        lastSpeechAt = Date()

        let ws = URLSession.shared.webSocketTask(with: url)
        wsTask = ws
        ws.resume()

        // Manual activity detection so PhoneDive enforces the user's exact pause_ms (default 1.2s)!
        let setup: [String: Any] = [
            "setup": [
                "model": "models/\(model)",
                "realtimeInputConfig": [
                    "automaticActivityDetection": ["disabled": true]
                ],
                "inputAudioTranscription": [:]
            ]
        ]
        sendJSON(ws, setup)
        sendJSON(ws, ["realtimeInput": ["activityStart": [:]]])

        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.listening {
                do {
                    let msg = try await ws.receive()
                    let raw: String
                    switch msg {
                    case .string(let s): raw = s
                    case .data(let d): raw = String(data: d, encoding: .utf8) ?? ""
                    @unknown default: continue
                    }
                    self.handleGeminiMessage(raw)
                } catch {
                    if self.listening && !self.finalized {
                        self.stop()
                        self.startAppleSpeech()
                    }
                    return
                }
            }
        }

        startMicEngine { [weak self] pcmData, rms in
            guard let self, self.listening, !self.finalized else { return }
            self.onRms?(rms)
            self.recordedPCM.append(pcmData)
            let now = Date()
            if rms > 0.045 {
                self.heardSpeech = true
                self.lastSpeechAt = now
            }
            let b64 = pcmData.base64EncodedString()
            if let ws = self.wsTask {
                self.sendJSON(ws, [
                    "realtimeInput": [
                        "audio": ["mimeType": "audio/pcm;rate=16000", "data": b64]
                    ]
                ])
            }
            let silenceMs = now.timeIntervalSince(self.lastSpeechAt) * 1000.0
            if self.heardSpeech && silenceMs >= Double(self.prefs.pauseMs) {
                self.finalized = true
                self.saveDebugWav(self.recordedPCM)
                if let ws = self.wsTask {
                    self.sendJSON(ws, ["realtimeInput": ["activityEnd": [:]]])
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(750))
                    guard let self, self.listening else { return }
                    let final = self.transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.stop()
                    if !final.isEmpty { self.onFinal?(final) }
                }
            }
        }
    }

    private func handleGeminiMessage(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        guard let sc = obj["serverContent"] as? [String: Any] else { return }
        if let input = sc["inputTranscription"] as? [String: Any],
           let text = input["text"] as? String, !text.isEmpty {
            transcriptBuffer += text
            let clean = transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { onPartial?(clean) }
        }
        if (sc["turnComplete"] as? Bool) == true && finalized {
            let final = transcriptBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            stop()
            if !final.isEmpty { onFinal?(final) }
        }
    }

    // MARK: - Apple On-Device Speech Fallback (`SFSpeechRecognizer`)

    private func startAppleSpeech() {
        let localeId = prefs.languageList.first ?? "ar-SA"
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            onError?("Speech recognizer unavailable")
            return
        }
        listening = true
        finalized = false
        heardSpeech = false
        transcriptBuffer = ""
        lastSpeechAt = Date()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        sfRequest = request

        sfTask = AudioTapBridge.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, errMsg in
            Task { @MainActor [weak self] in
                guard let self, self.listening else { return }
                if let txt = text {
                    if !txt.isEmpty {
                        self.transcriptBuffer = txt
                        self.heardSpeech = true
                        self.lastSpeechAt = Date()
                        self.onPartial?(txt)
                    }
                    if isFinal && !self.finalized {
                        self.finalized = true
                        self.stop()
                        if !txt.isEmpty { self.onFinal?(txt) }
                    }
                } else if let errMsg, !self.finalized {
                    self.stop()
                    self.onError?(errMsg)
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
                    guard let self, self.listening, !self.finalized else { return }
                    self.onRms?(rms)
                    if rms > 0.045 { self.heardSpeech = true; self.lastSpeechAt = Date() }
                    let silenceMs = Date().timeIntervalSince(self.lastSpeechAt) * 1000.0
                    if self.heardSpeech && silenceMs >= Double(self.prefs.pauseMs) && !self.transcriptBuffer.isEmpty {
                        self.finalized = true
                        let final = self.transcriptBuffer
                        self.stop()
                        self.onFinal?(final)
                    }
                }
            }
            guard ok else { stop(); onError?("Audio format unavailable"); return }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            onError?("Mic failed: \(error.localizedDescription)")
        }
    }

    private func startMicEngine(onChunk: @escaping @MainActor (Data, Float) -> Void) {
        let engine = AVAudioEngine()
        audioEngine = engine
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playAndRecord || session.mode != .voiceChat { try session.setCategory(.playAndRecord, mode: .voiceChat, options: BackgroundKeepAlive.voiceOptions) }
            try session.setPreferredSampleRate(16000)
            try session.setActive(true)
            let input = engine.inputNode
            let hwFormat = input.outputFormat(forBus: 0)
            let ok = AudioTapBridge.installPCM16kTap(on: input, hwFormat: hwFormat) { data, rms in
                Task { @MainActor in onChunk(data, rms) }
            }
            guard ok else {
                stop()
                onError?("Audio converter unavailable")
                return
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            onError?("Could not start mic: \(error.localizedDescription)")
        }
    }

    private func sendJSON(_ ws: URLSessionWebSocketTask, _ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(str)) { _ in }
    }

    private func saveDebugWav(_ pcm: Data) {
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
    }
}

/// Bilingual natural TTS engine: `off` | `gemini_tts` (`gemini-3.8-flash-tts`) | `system` (`AVSpeechSynthesizer`).
@MainActor
final class SpeechSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    private let prefs: PhoneDivePrefs
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var playTask: Task<Void, Never>?
    private(set) var speaking = false

    init(prefs: PhoneDivePrefs) {
        self.prefs = prefs
        super.init()
        synth.delegate = self
    }

    func speak(_ text: String, force: Bool = false) {
        let mode = prefs.ttsMode
        guard (force || mode != .off), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        stop()
        speaking = true
        let useGemini = (mode == .gemini || (force && !prefs.geminiKey.isEmpty)) && !prefs.geminiKey.isEmpty
        if useGemini {
            playTask = Task { [weak self] in
                guard let self else { return }
                let ok = await self.speakGemini(text)
                if !ok && !Task.isCancelled { self.speakSystem(text) }
                else { self.speaking = false }
            }
        } else {
            speakSystem(text)
        }
    }

    func stop() {
        playTask?.cancel(); playTask = nil
        player?.stop(); player = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speaking = false
    }

    private func speakSystem(_ text: String) {
        let utt = AVSpeechUtterance(string: text)
        let lang = Words.hasArabic(text) ? "ar-SA" : "en-US"
        utt.voice = AVSpeechSynthesisVoice(language: lang)
        utt.rate = 0.52
        synth.speak(utt)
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
        let wav = wrapPCM24kAsWAV(pcm)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: wav)
            player = p
            p.play()
            while p.isPlaying && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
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
        Task { @MainActor in self.speaking = false }
    }
}
