import AVFAudio
import Foundation
import NaturalLanguage
import Observation
#if canImport(DiveVoice)
import DiveVoice
#endif

/// Manages the optional on-device Paradee-8M (distilled Kokoro) CPU neural voice (28 MB).
/// Downloads once from Hugging Face with SHA-256 verification and runs CPU-only so it keeps
/// speaking behind other apps on iOS 27 without hitting CoreML/ANE crashes.
/// If it ever crashes mid-synthesis, a sentinel file triggers permanent fallback to system voice.
@MainActor
@Observable
final class NeuralReplyVoice {
    static let shared = NeuralReplyVoice()

    enum State: Equatable {
        case none
        case loading(Double)
        case ready
        case failed
    }

    private(set) var state: State = .none
    @ObservationIgnored private var trusted = UserDefaults.standard.object(forKey: "neural_voice_trusted") as? Bool ?? true

    #if canImport(DiveVoice)
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "PhoneDiveVoice")
    @ObservationIgnored private lazy var tryingSentinel = folder.appending(path: "trying")
    @ObservationIgnored private lazy var engine = ReplyVoice(folder)
    @ObservationIgnored private var activeSynthCount = 0

    private init() {
        guard VoiceFiles.complete(in: folder) else { return }
        state = .ready
        if FileManager.default.fileExists(atPath: tryingSentinel.path) {
            try? FileManager.default.removeItem(at: tryingSentinel)
            trusted = false
            UserDefaults.standard.set(false, forKey: "neural_voice_trusted")
        }
    }

    var isSupportedBuild: Bool { true }

    func canSpeak(language: String) -> Bool {
        trusted && state == .ready && ReplyVoice.speaks(language)
    }

    func warm() {
        guard trusted, state == .ready else { return }
        Task { _ = await synthesize(text: "", language: "en") }
    }

    func synthesize(text: String, language: String) async -> [Float]? {
        guard canSpeak(language: language) else { return nil }
        if activeSynthCount == 0 {
            FileManager.default.createFile(atPath: tryingSentinel.path, contents: nil)
        }
        activeSynthCount += 1
        defer {
            activeSynthCount = max(0, activeSynthCount - 1)
            if activeSynthCount == 0 {
                try? FileManager.default.removeItem(at: tryingSentinel)
            }
        }
        if text.isEmpty {
            try? await engine.load()
            return nil
        }
        guard let samples = try? await engine.sound(for: text, language: language), !samples.isEmpty else {
            return nil
        }
        return samples
    }

    func prepareDownload() {
        guard trusted, state == .none || state == .failed else { return }
        state = .loading(0)
        Task {
            do {
                try await VoiceFiles.download(to: folder) { part in
                    Task { @MainActor in
                        if case .loading = NeuralReplyVoice.shared.state {
                            NeuralReplyVoice.shared.state = .loading(part)
                        }
                    }
                }
                state = .ready
                warm()
            } catch {
                state = .failed
            }
        }
    }
    #else
    private init() {}
    var isSupportedBuild: Bool { false }
    func canSpeak(language: String) -> Bool { false }
    func warm() {}
    func synthesize(text: String, language: String) async -> [Float]? { nil }
    func prepareDownload() {}
    #endif

    var statusNote: String {
        switch state {
        case .loading(let p): return L10n.f("tts.neural.preparing", Int(p * 100))
        case .ready: return L10n.t("tts.neural.ready")
        case .failed: return L10n.t("tts.neural.failed")
        case .none: return L10n.t("tts.neural.hint")
        }
    }
}

/// Background-safe spoken reply engine for Skydive (adapted from Mobile Dive Build 25 `SpokenReply`).
///
/// iOS 27 refuses to start a new audio queue from behind another app during ScreenCaptureKit sharing.
/// Pre-starting a dedicated 24 kHz mono `AVAudioEngine` + `AVAudioPlayerNode` while PhoneDive is still
/// in the foreground lets Paradee-8M, Gemini Neural TTS, and Apple's enhanced voices all speak reliably
/// while PhoneDive stays in the background driving other apps.
@MainActor
final class SkydiveSpokenReply {
    private let prefs: PhoneDivePrefs
    private let onMicMuteChanged: (Bool) -> Void
    private var synthesizer = SkydiveSpokenReply.makeSynthesizer()
    private var voices = [String: AVSpeechSynthesisVoice]()
    private var turnTask: Task<Void, Never>?
    private var turnGeneration: UInt64 = 0
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private static let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var playingUntil = 0.0
    private var voicedText = ""

    var onLog: ((String) -> Void)?

    init(prefs: PhoneDivePrefs, onMicMuteChanged: @escaping (Bool) -> Void) {
        self.prefs = prefs
        self.onMicMuteChanged = onMicMuteChanged
    }

    private static func makeSynthesizer() -> AVSpeechSynthesizer {
        let s = AVSpeechSynthesizer()
        s.usesApplicationAudioSession = true
        return s
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var isSpeaking: Bool { synthesizer.isSpeaking || now < playingUntil }
    var isTalking: Bool { !voicedText.isEmpty || isSpeaking }

    /// Headphones / Bluetooth hands-free don't leak speaker audio back into the microphone.
    private static var usingHeadphones: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return !outputs.isEmpty && outputs.allSatisfy {
            [.headphones, .bluetoothHFP, .bluetoothLE, .bluetoothA2DP].contains($0)
        }
    }

    /// Call while PhoneDive is active (at session start and on every foreground return) so the audio
    /// engine is already running before iOS puts PhoneDive behind another app.
    func prepare() {
        guard prefs.ttsMode != .off, engine?.isRunning != true else { return }
        let eng = AVAudioEngine()
        let node = AVAudioPlayerNode()
        eng.attach(node)
        eng.connect(node, to: eng.mainMixerNode, format: Self.pcmFormat)
        guard (try? eng.start()) != nil else { return }
        node.play()
        self.engine = eng
        self.player = node
        if prefs.ttsMode == .neural {
            NeuralReplyVoice.shared.prepareDownload()
            NeuralReplyVoice.shared.warm()
        }
    }

    func finish() {
        stop()
        engine?.stop()
        engine = nil
        player = nil
    }

    func say(_ text: String) {
        guard prefs.ttsMode != .off else { return }
        prepare()

        // If an answer grew incrementally, speak only the new suffix instead of restarting.
        let append = isSpeaking && !voicedText.isEmpty && text.hasPrefix(voicedText)
        let words = (append ? String(text.dropFirst(voicedText.count)) : text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }

        turnGeneration &+= 1
        let gen = turnGeneration
        turnTask?.cancel()
        if !append { hush() }

        let inEar = Self.usingHeadphones
        let keepMicOpen = inEar || prefs.listenWhileSpeaking
        if !keepMicOpen {
            onMicMuteChanged(true)
        }

        turnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let start = self.now
            let lang = self.detectLanguage(of: words)

            var samples: [Float]? = nil
            var usedEngine = "system"

            if self.engine?.isRunning == true {
                if self.prefs.ttsMode == .neural, NeuralReplyVoice.shared.canSpeak(language: lang) {
                    samples = await NeuralReplyVoice.shared.synthesize(text: words, language: lang)
                    if samples != nil { usedEngine = "paradee" }
                }
                if samples == nil, self.prefs.ttsMode == .gemini, !self.prefs.geminiKey.isEmpty {
                    samples = await self.fetchGeminiPCM24k(words)
                    if samples != nil { usedEngine = "gemini" }
                }
            }

            guard !Task.isCancelled, self.turnGeneration == gen else {
                if self.turnGeneration == gen, !keepMicOpen { self.onMicMuteChanged(false) }
                return
            }

            let synthMs = Int((self.now - start) * 1000)
            if let samples, self.engine?.isRunning == true {
                self.schedulePCM(samples)
            } else {
                usedEngine = "system"
                let utt = AVSpeechUtterance(string: words)
                utt.voice = self.bestSystemVoice(for: lang, text: words)
                utt.rate = 0.51
                self.synthesizer.speak(utt)
            }
            self.voicedText = text

            let deadline = max(self.playingUntil, self.now + 3.0 + 0.3 * Double(text.count))
            repeat {
                do { try await Task.sleep(for: .milliseconds(80)) } catch {
                    if self.turnGeneration == gen, !keepMicOpen { self.onMicMuteChanged(false) }
                    return
                }
            } while (self.now - start < Double(synthMs) / 1000.0 + 0.45) || (self.isSpeaking && self.now < deadline)

            // Wait out room echo before reopening the mic on speaker.
            if !keepMicOpen {
                do { try await Task.sleep(for: .milliseconds(250)) } catch {
                    if self.turnGeneration == gen { self.onMicMuteChanged(false) }
                    return
                }
                if self.turnGeneration == gen {
                    self.onMicMuteChanged(false)
                }
            }
            if self.turnGeneration == gen {
                self.voicedText = ""
                self.onLog?("skydive-tts: \(usedEngine) (\(synthMs)ms synth, \(inEar ? "headphones" : "speaker"), mic \(keepMicOpen ? "open" : "paused"))")
            }
        }
    }

    func stop() {
        turnGeneration &+= 1
        turnTask?.cancel()
        turnTask = nil
        hush()
        onMicMuteChanged(false)
    }

    private func hush() {
        voicedText = ""
        if now < playingUntil {
            playingUntil = 0
            player?.stop()
            player?.play()
        }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer = Self.makeSynthesizer()
        }
    }

    private func schedulePCM(_ samples: [Float]) {
        guard let player,
              let buf = AVAudioPCMBuffer(pcmFormat: Self.pcmFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = buf.frameCapacity
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                buf.floatChannelData?[0].update(from: base, count: samples.count)
            }
        }
        player.scheduleBuffer(buf, completionHandler: nil)
        playingUntil = max(playingUntil, now) + Double(samples.count) / Self.pcmFormat.sampleRate
    }

    private func fetchGeminiPCM24k(_ text: String) async -> [Float]? {
        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/\(prefs.geminiTtsModel):generateContent?key=\(prefs.geminiKey)"
        guard let url = URL(string: urlStr) else { return nil }
        let body: [String: Any] = [
            "contents": [["parts": [["text": text]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": prefs.geminiVoice]]]
            ]
        ]
        var req = URLRequest(url: url, timeoutInterval: 12)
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
              let raw = Data(base64Encoded: b64),
              raw.count >= 2 else { return nil }

        // Skip optional 44-byte RIFF WAV header if present.
        let pcmStart = (raw.count > 44 && raw.prefix(4) == Data("RIFF".utf8)) ? 44 : 0
        let sampleCount = (raw.count - pcmStart) / 2
        guard sampleCount > 0 else { return nil }
        var floats = [Float](repeating: 0, count: sampleCount)
        raw.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            let int16Ptr = base.advanced(by: pcmStart).assumingMemoryBound(to: Int16.self)
            for i in 0..<sampleCount {
                floats[i] = Float(Int16(littleEndian: int16Ptr[i])) / 32768.0
            }
        }
        return floats
    }

    private func detectLanguage(of text: String) -> String {
        if Words.hasArabic(text) { return "ar" }
        let chosen = VoiceLanguages.normalize(prefs.languageMode)
        if chosen != VoiceLanguages.autoCode {
            return String(chosen.prefix { $0 != "-" })
        }
        if text.count >= 12, let guess = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue {
            return String(guess.prefix { $0 != "-" })
        }
        let home = Locale.preferredLanguages.first ?? "en-US"
        return String(home.prefix { $0 != "-" })
    }

    private func bestSystemVoice(for language: String, text: String) -> AVSpeechSynthesisVoice? {
        if let cached = voices[language] { return cached }
        let preferredLocale = language == "ar" ? "ar-SA" : (Locale.preferredLanguages.first ?? "en-US")
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.prefix { $0 != "-" } == language
                && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let local = candidates.contains { $0.language == preferredLocale } ? preferredLocale : candidates.first?.language
        let enhanced = candidates.filter { $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == local ? 1 : 0) < ($1.quality.rawValue, $1.language == local ? 1 : 0) }
        let chosen = enhanced ?? local.flatMap(AVSpeechSynthesisVoice.init(language:))
        voices[language] = chosen
        return chosen
    }
}
