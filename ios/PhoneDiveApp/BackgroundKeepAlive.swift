@preconcurrency import AVFoundation
import Foundation

/// Keeps PhoneDive running in the background while the user is in Settings.
///
/// iOS suspends a background app after about 30 seconds. The pairing connection lives in this
/// process, so the pairing broke while the user entered the passcode and the code. A silent audio
/// output (UIBackgroundModes `audio`) keeps the process alive. It mixes with other audio, so it
/// does not stop the user's music.
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    /// The audio options of every PhoneDive voice session. `.mixWithOthers` keeps the user's music
    /// playing, and iOS requires a mixable session to activate it in the background.
    nonisolated static let voiceOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]

    private var holders = Set<String>()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    private var observers: [NSObjectProtocol] = []

    var isRunning: Bool { engine?.isRunning == true }

    private init() {
        // Another engine (the voice session) can change the audio route or category. That stops this
        // engine, and iOS then suspends the app in the background. Start it again while it has holders.
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            .AVAudioEngineConfigurationChange,
            AVAudioSession.interruptionNotification,
            AVAudioSession.mediaServicesWereResetNotification,
        ]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { BackgroundKeepAlive.shared.restartIfNeeded() }
            })
        }
    }

    private func restartIfNeeded() {
        guard !holders.isEmpty, engine?.isRunning != true else { return }
        DiagnosticsLog.shared.write("keep-alive: engine stopped, start again")
        stopEngine()
        startEngine()
    }

    /// Starts the silent output for [reason]. Several reasons can hold it at the same time.
    func acquire(_ reason: String) {
        if holders.insert(reason).inserted { DiagnosticsLog.shared.write("keep-alive: on (\(reason))") }
        if engine?.isRunning == true { return }
        startEngine()
    }

    func release(_ reason: String) {
        if holders.remove(reason) != nil { DiagnosticsLog.shared.write("keep-alive: off (\(reason))") }
        guard holders.isEmpty else { return }
        stopEngine()
    }

    private func startEngine() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Use the voice category from the start. iOS does not let a background app change the
            // category, so the microphone could not start later from the island Talk button.
            if session.category != .playAndRecord || session.mode != .voiceChat {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: Self.voiceOptions)
            }
            try session.setActive(true)
        } catch {
            NSLog("PhoneDive keep-alive: audio session failed: \(error.localizedDescription)")
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return }
        buffer.frameLength = buffer.frameCapacity // The buffer is all zeros: silence.
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            self.engine = engine
            self.player = player
        } catch {
            NSLog("PhoneDive keep-alive: engine failed: \(error.localizedDescription)")
        }
    }

    private func stopEngine() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}
