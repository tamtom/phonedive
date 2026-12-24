// Adapted for PhoneDive from PallavAg/mobile-dive & JuanQuenga/skydive-ios (Apache-2.0).
import AVFAudio
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Resamples ScreenCaptureKit's native mic CMSampleBuffer into 48 kHz mono Int16 PCM packets for WebRTC.
final class SkydiveCaptureAudio {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                       channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var output: AVAudioPCMBuffer?

    enum Failure: Error { case format, copy, conversion }

    func process(_ sample: CMSampleBuffer, send: (Data, Float) -> Void) throws {
        let n = sample.numSamples
        guard n > 0 else { return }
        guard n <= 96_000, let description = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              asbd.pointee.mFormatID == kAudioFormatLinearPCM,
              let source = AVAudioFormat(streamDescription: asbd),
              (8_000...192_000).contains(source.sampleRate),
              (1...8).contains(source.channelCount) else { throw Failure.format }
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: target)
            converter?.primeMethod = .none
            input = nil
        }
        let count = AVAudioFrameCount(n)
        let capacity = AVAudioFrameCount(ceil(Double(count) * target.sampleRate / source.sampleRate)) + 64
        if (input?.frameCapacity ?? 0) < count {
            input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count)
        }
        if (output?.frameCapacity ?? 0) < capacity {
            output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)
        }
        guard let converter, let input, let output else { throw Failure.format }
        input.frameLength = count
        output.frameLength = 0
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(count), into: input.mutableAudioBufferList
        ) == noErr else { throw Failure.copy }
        var consumed = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if consumed {
                state.pointee = .noDataNow
                return nil
            }
            consumed = true
            state.pointee = .haveData
            return input
        }
        guard result != .error else { throw Failure.conversion }
        guard let pcm = output.int16ChannelData?[0] else { throw Failure.conversion }
        let frames = Int(output.frameLength)
        for offset in stride(from: 0, to: frames, by: 960) {
            let slice = UnsafeBufferPointer(start: pcm + offset, count: min(960, frames - offset))
            var peak = 0
            for item in slice { peak = max(peak, abs(Int(item))) }
            send(Data(buffer: slice), Float(peak) / 32_768)
        }
    }
}

/// Pooled BGRA CVPixelBuffer renderer with byte-level duplicate skipping and post-scroll inertia motion detection.
struct SkydivePreparedScreen: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let duplicate: Bool
    var moving: Bool = false
}

actor SkydiveScreenRenderer {
    private var pool: CVPixelBufferPool?
    private var previous: CVPixelBuffer?
    private var previousTime = Date.distantPast
    private let width: Int
    private let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    func prepare(_ image: CGImage, time: Date, compareWith: Date?, scrollEnded: Date? = nil) -> SkydivePreparedScreen? {
        guard !Task.isCancelled else { return nil }
        if pool == nil {
            let format: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ]
            guard CVPixelBufferPoolCreate(nil, nil, format as CFDictionary, &pool) == kCVReturnSuccess else { return nil }
        }
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
              let pixel = output, CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        let stride = CVPixelBufferGetBytesPerRow(pixel)
        guard let base = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(
                  data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = abs(image.width - width) <= 1 && abs(image.height - height) <= 1 ? .none : .high
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        let area = SkydiveScreenFit.area(of: CGSize(width: image.width, height: image.height), in: whole.size)
        if area.width < 1 || area.height < 1 {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(whole)
        }
        context.draw(
            image,
            in: CGRect(
                x: area.minX * whole.width,
                y: (1 - area.maxY) * whole.height,
                width: area.width * whole.width,
                height: area.height * whole.height
            )
        )
        context.flush()

        // Post-scroll inertia detection (adapted from Mobile Dive `SkydiveRenderer`):
        // Compare two distinct post-lift captures spaced >= 120 ms apart so list momentum finishes
        // before handing the settled frame to Skydive, while tolerating a small localized fading control.
        if let lift = scrollEnded, time.timeIntervalSince(lift) < 2.0 {
            let spacing = 0.12
            if previousTime > lift, time.timeIntervalSince(previousTime) < spacing {
                return SkydivePreparedScreen(buffer: pixel, duplicate: false, moving: true)
            }
            var moving = true
            if previousTime > lift, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
               CVPixelBufferLockBaseAddress(previous, .readOnly) == kCVReturnSuccess {
                defer { CVPixelBufferUnlockBaseAddress(previous, .readOnly) }
                if let last = CVPixelBufferGetBaseAddress(previous) {
                    var changed = 0
                    var samples = 0
                    var firstChanged = height
                    var lastChanged = -1
                    let inset = height / 6
                    for y in Swift.stride(from: inset, to: height - inset / 2, by: max(1, height / 160)) {
                        let before = changed
                        for x in Swift.stride(from: width / 32, to: width - width / 32, by: max(1, width / 96)) {
                            let offset = y * stride + x * 4
                            for channel in 0..<3 {
                                let a = Int(base.load(fromByteOffset: offset + channel, as: UInt8.self))
                                let b = Int(last.load(fromByteOffset: offset + channel, as: UInt8.self))
                                if abs(a - b) > 24 { changed += 1; break }
                            }
                            samples += 1
                        }
                        if changed - before >= 2 {
                            firstChanged = min(firstChanged, y)
                            lastChanged = y
                        }
                    }
                    let localized = time.timeIntervalSince(lift) >= 0.4
                        && lastChanged - firstChanged < height / 9
                        && changed * 100 <= samples * 4
                    moving = changed * 100 > samples && !localized
                }
            }
            previous = pixel
            previousTime = time
            return SkydivePreparedScreen(buffer: pixel, duplicate: false, moving: moving)
        }

        if compareWith == previousTime, let previous, CVPixelBufferGetBytesPerRow(previous) == stride,
           CVPixelBufferLockBaseAddress(previous, .readOnly) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(previous, .readOnly) }
            if let last = CVPixelBufferGetBaseAddress(previous) {
                let equal = stride == width * 4
                    ? memcmp(base, last, stride * height) == 0
                    : (0..<height).allSatisfy { row in
                        memcmp(base.advanced(by: row * stride), last.advanced(by: row * stride), width * 4) == 0
                    }
                if equal { return SkydivePreparedScreen(buffer: pixel, duplicate: true) }
            }
        }
        previous = pixel
        previousTime = time
        return SkydivePreparedScreen(buffer: pixel, duplicate: false)
    }
}

#if !targetEnvironment(simulator)
import CoreImage
import ImageIO
@preconcurrency import ScreenCaptureKit

private final class SkydiveMediaSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let videoQueue = DispatchQueue(label: "app.phonedive.skydive.display", qos: .userInitiated)
    let audioQueue = DispatchQueue(label: "app.phonedive.skydive.voice", qos: .userInteractive)
    private let audio = SkydiveCaptureAudio()
    private let fail: @Sendable (String?) -> Void
    private let lock = NSLock()
    private var sink: (@Sendable (Data, Float) -> Void)?
    private var current: CGImage?
    private var videoAt = 0.0
    private var audioAt = 0.0
    private var peak: Float = 0
    private var changed: (@Sendable () -> Void)?

    private var pending: (CVPixelBuffer, TimeInterval)?
    private var scheduled = false
    private var nextRender = 0.0
    private let renderer = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(pcm: @escaping @Sendable (Data, Float) -> Void, fail: @escaping @Sendable (String?) -> Void) {
        self.sink = pcm
        self.fail = fail
        super.init()
    }

    var latestFrame: CGImage? { lock.withLock { current } }
    var lastFrameAt: Double { lock.withLock { videoAt } }
    var lastAudioAt: Double { lock.withLock { audioAt } }
    var level: Float { lock.withLock { peak } }
    private var live: Bool { lock.withLock { sink != nil } }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func watch(_ change: @escaping @Sendable () -> Void) { lock.withLock { changed = change } }

    @discardableResult
    func invalidate() -> Bool {
        lock.withLock {
            guard sink != nil else { return false }
            sink = nil
            changed = nil
            current = nil
            videoAt = 0
            audioAt = 0
            peak = 0
            return true
        }
    }

    private func finish(_ reason: String?) {
        if invalidate() { fail(reason) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let failure = error as NSError
        let stopped = failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.userStopped.rawValue
        DiagnosticsLog.shared.write("skydive: SCStream stopped domain=\(failure.domain) code=\(failure.code)")
        finish(stopped ? nil : "Screen sharing ended (code \(failure.code)). Start again when you're ready.")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard live, sample.isValid else { return }
        switch type {
        case .microphone:
            guard sample.dataReadiness == .ready else { return }
            do {
                try audio.process(sample) { data, volume in
                    let destination = lock.withLock { () -> (@Sendable (Data, Float) -> Void)? in
                        guard let sink else { return nil }
                        audioAt = now
                        peak = max(volume, peak * 0.86)
                        return sink
                    }
                    destination?(data, volume)
                }
            } catch {
                finish("The microphone format changed. Check the input and try again.")
            }
        case .screen:
            receiveFrame(sample)
        default:
            break
        }
    }

    private func receiveFrame(_ sample: CMSampleBuffer) {
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first
        if let value = info?[.status] as? NSNumber, let status = SCFrameStatus(rawValue: value.intValue) {
            switch status {
            case .idle: return
            case .stopped: finish(nil); return
            case .blank, .suspended:
                pending = nil
                lock.withLock { current = nil; videoAt = 0 }
                return
            default: break
            }
        }
        guard sample.dataReadiness == .ready, let pixels = sample.imageBuffer else { return }
        let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value
        guard CVPixelBufferGetHeight(pixels) > CVPixelBufferGetWidth(pixels),
              orientation == nil || orientation == CGImagePropertyOrientation.up.rawValue else {
            finish("Turn your iPhone upright, then start again.")
            return
        }
        let t = now
        pending = (pixels, t)
        guard !scheduled else { return }
        if t >= nextRender {
            render()
        } else {
            scheduled = true
            videoQueue.asyncAfter(deadline: .now() + (nextRender - t)) { [weak self] in self?.render() }
        }
    }

    private func render() {
        scheduled = false
        guard let (pixels, when) = pending, live else { pending = nil; return }
        pending = nil
        nextRender = now + 1.0 / 24
        let image = CIImage(cvPixelBuffer: pixels)
        let ratio = min(1, 1536 / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        guard let output = renderer.createCGImage(scaled, from: scaled.extent.integral,
                                                  format: .RGBA8, colorSpace: space) else {
            finish("Couldn't read the screen. Stop sharing and try again.")
            return
        }
        let change = lock.withLock { () -> (@Sendable () -> Void)? in
            guard sink != nil else { return nil }
            current = output
            videoAt = when
            return changed
        }
        change?()
    }
}

/// System ScreenCaptureKit picker capturing both the entire screen and microphone for Skydive,
/// matching `PallavAg/mobile-dive`'s `PhoneCapture`.
@MainActor
final class SkydiveCapture: NSObject, SCContentSharingPickerObserver {
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    var latestFrame: CGImage? { media?.latestFrame }
    var lastFrameAt: TimeInterval { media?.lastFrameAt ?? 0 }
    var lastAudioAt: TimeInterval { media?.lastAudioAt ?? 0 }
    var level: Float { media?.level ?? 0 }
    var size: CGSize {
        guard let image = latestFrame else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }
    func watch(_ change: @escaping @Sendable () -> Void) { media?.watch(change) }

    private enum Stage { case idle, permission, picker, starting, live, ended }
    private var stage: Stage = .idle
    private let pcm: @Sendable (Data, Float) -> Void
    private let picker = SCContentSharingPicker.shared
    private var observing = false
    private var media: SkydiveMediaSink?
    private var capture: SCStream?
    private var notices = [NSObjectProtocol]()
    private var watchdog: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private static weak var audioOwner: SkydiveCapture?

    let voice: Bool
    private let inPlace: Bool
    init(voice: Bool, inPlace: Bool, pcm: @escaping @Sendable (Data, Float) -> Void) {
        self.voice = voice
        self.inPlace = inPlace
        self.pcm = pcm
        super.init()
    }

    func present() {
        guard stage == .idle else { return }
        stage = .permission
        Task { @MainActor [weak self] in
            let granted = self?.voice == true ? await AVAudioApplication.requestRecordPermission() : true
            guard let self, stage == .permission else { return }
            guard granted else {
                end("Allow Microphone in Settings → Apps → PhoneDive.")
                return
            }
            guard inPlace || UIApplication.shared.applicationState != .background else {
                end("Return to PhoneDive to start screen sharing.")
                return
            }
            guard picker.isAvailable else {
                end("End any other screen sharing session and try again.")
                return
            }
            stage = .picker
            picker.add(self)
            observing = true
            var settings = SCContentSharingPickerConfiguration()
            settings.showsMicrophoneControl = voice
            picker.defaultConfiguration = settings
            picker.isActive = true
            picker.present(using: .display)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            if self?.stage == .picker { self?.end(nil) }
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            self?.end("Couldn't open screen sharing. Please try again.")
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                          for stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, observing, stage != .ended else { return }
            guard filter.style == .display else { end("Choose Share Entire Screen to control other apps."); return }
            guard !voice || filter.isMicrophoneEnabled else { end("Turn on Microphone in the sharing panel and try again."); return }
            guard stage == .picker else { return }
            guard UIApplication.shared.isProtectedDataAvailable else { end(nil); return }
            stage = .starting
            await start(filter)
        }
    }

    private func start(_ filter: SCContentFilter) async {
        do {
            if voice {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                Self.audioOwner = self
            }
            observeInterruptions()

            let config = SCStreamConfiguration()
            config.capturesAudio = false
            let points = filter.contentRect.size
            if points.width > 0, points.height > 0 {
                guard points.height > points.width else {
                    end("Turn your iPhone upright and try again.")
                    return
                }
                let scale = min(max(1, CGFloat(filter.pointPixelScale)), 1536 / points.height)
                config.width = max(2, Int((points.width * scale / 2).rounded()) * 2)
                config.height = max(2, Int((points.height * scale / 2).rounded()) * 2)
            }

            let output = SkydiveMediaSink(pcm: pcm) { [weak self] message in
                Task { @MainActor in self?.end(message) }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            media = output
            capture = stream
            if voice { try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.audioQueue) }
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.videoQueue)

            let start = ProcessInfo.processInfo.systemUptime
            watchdog = Task { @MainActor [weak self] in
                var unavailableSince: TimeInterval?
                var microphone = SkydiveMicWatch()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, !Task.isCancelled, stage != .ended else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if stage == .live && !stream.isCapturing { end(nil); return }
                    if stage == .live && latestFrame == nil {
                        if unavailableSince == nil { unavailableSince = now }
                    } else {
                        unavailableSince = nil
                    }
                    if (stage == .starting && now - start > 12) || now - (unavailableSince ?? now) > 2 {
                        end("Screen sharing paused. Return to PhoneDive and try again.")
                        return
                    }
                    guard voice else { continue }
                    if stage == .live {
                        switch microphone.step(at: now, lastAudio: lastAudioAt) {
                        case .fine: break
                        case .reclaim: Self.reclaim()
                        case .lost:
                            end("Another app kept the microphone, so the Skydive session ended.")
                            return
                        }
                    } else if now - max(start, lastAudioAt) > 6 {
                        end("No microphone audio. Close other screen viewers and try again.")
                        return
                    }
                }
            }

            try await stream.startCapture()
            guard stage == .starting else { try? await stream.stopCapture(); return }
            while stage == .starting {
                if latestFrame != nil && (!voice || lastAudioAt > 0) {
                    stage = .live
                    onReady?()
                    return
                }
                try await Task.sleep(for: .milliseconds(40))
            }
        } catch {
            if stage != .ended { end("Couldn't start sharing. Check your microphone and try again.") }
        }
    }

    private static func reclaim() {
        Task.detached(priority: .userInitiated) { try? AVAudioSession.sharedInstance().setActive(true) }
    }

    private func observeInterruptions() {
        let center = NotificationCenter.default
        if voice {
            notices.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                              object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.stage != .ended { Self.reclaim() } }
            })
        }
        notices.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.end("Your iPhone locked, so the Skydive session ended.") }
        })
    }

    private func end(_ reason: String?) {
        guard stage != .ended else { return }
        let notify = onEnd
        terminate()
        notify?(reason)
    }

    private func terminate() {
        guard stage != .ended else { return }
        stage = .ended
        onEnd = nil
        onReady = nil
        media?.invalidate()
        media = nil
        watchdog?.cancel()
        watchdog = nil
        for notice in notices { NotificationCenter.default.removeObserver(notice) }
        notices.removeAll()
        if observing {
            observing = false
            picker.remove(self)
            picker.isActive = false
        }
        let stream = capture
        capture = nil
        cleanup = Task { @MainActor [self] in
            if let stream { try? await stream.stopCapture() }
            if Self.audioOwner === self {
                Self.audioOwner = nil
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    func stop() async {
        terminate()
        await cleanup?.value
    }
}
#else
@MainActor
final class SkydiveCapture: NSObject {
    var onReady: (() -> Void)?
    var onEnd: ((String?) -> Void)?
    let latestFrame: CGImage? = nil
    let lastFrameAt: TimeInterval = 0
    let lastAudioAt: TimeInterval = 0
    let level: Float = 0
    let size: CGSize = .zero
    let voice: Bool
    init(voice: Bool, inPlace: Bool, pcm: @escaping @Sendable (Data, Float) -> Void) { self.voice = voice; super.init() }
    func watch(_ change: @escaping @Sendable () -> Void) {}
    func present() { onEnd?("Use a physical iPhone to share the screen and microphone with Skydive.") }
    func stop() async { onReady = nil; onEnd = nil }
}
#endif
