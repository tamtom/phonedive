#if !targetEnvironment(simulator)
import CoreImage
import Foundation
@preconcurrency import ScreenCaptureKit
import UIKit

/// Display only. The live provider owns its microphone and audio session.
@MainActor
final class SharedDisplay: NSObject, SCContentSharingPickerObserver {
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var consuming: Task<Void, Never>?
    private var waiting: CheckedContinuation<Bool, Never>?
    private var active = false
    private let receive: (CGImage?) -> Void
    private let ended: () -> Void

    init(receive: @escaping (CGImage?) -> Void, ended: @escaping () -> Void) {
        self.receive = receive
        self.ended = ended
    }

    func begin() async -> Bool {
        guard UIApplication.shared.applicationState == .active, picker.isAvailable else { return false }
        active = true
        return await withTaskCancellationHandler {
            await withCheckedContinuation { ready in
                waiting = ready
                picker.add(self)
                picker.isActive = true
                picker.present(using: .display)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    func stop() {
        guard active else { return }
        active = false
        picker.remove(self)
        picker.isActive = false
        consuming?.cancel()
        consuming = nil
        waiting?.resume(returning: false)
        waiting = nil
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
    }

    private func fail() {
        guard active else { return }
        let started = waiting == nil
        stop()
        receive(nil)
        if started { ended() }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.fail() }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.fail() }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                                         for stream: SCStream?) {
        Task { @MainActor in await self.start(filter) }
    }

    private func start(_ filter: SCContentFilter) async {
        guard active, stream == nil, filter.style == .display,
              filter.contentRect.height > filter.contentRect.width, filter.contentRect.width > 0 else {
            fail()
            return
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = false
        let scale = min(CGFloat(filter.pointPixelScale), 1536 / filter.contentRect.height)
        config.width = Int(filter.contentRect.width * scale / 2) * 2
        config.height = Int(filter.contentRect.height * scale / 2) * 2
        let pipe = AsyncStream<CGImage?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = DisplaySink(pipe.continuation)
        let capture = SCStream(filter: filter, configuration: config, delegate: sink)
        stream = capture
        do {
            try capture.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "app.phonedive.display"))
            try await capture.startCapture()
            guard active else { try? await capture.stopCapture(); return }
            consuming = Task { [weak self, sink] in
                defer { withExtendedLifetime(sink) {} }
                for await image in pipe.stream {
                    guard let self, active, !Task.isCancelled else { return }
                    receive(image)
                    if image != nil {
                        waiting?.resume(returning: true)
                        waiting = nil
                    }
                }
                self?.fail()
            }
            try await Task.sleep(for: .seconds(5))
            if waiting != nil { fail() }
        } catch {
            fail()
        }
    }
}

private final class DisplaySink: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private let output: AsyncStream<CGImage?>.Continuation
    private let renderer = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

    init(_ output: AsyncStream<CGImage?>.Continuation) { self.output = output }

    func stream(_ stream: SCStream, didStopWithError error: Error) { output.finish() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]])?.first
        if let raw = info?[.status] as? NSNumber, let status = SCFrameStatus(rawValue: raw.intValue) {
            switch status {
            case .idle: return
            case .stopped: output.finish(); return
            case .blank, .suspended: output.yield(nil); return
            default: break
            }
        }
        guard let buffer = sample.imageBuffer else { return }
        let orientation = (info?[.videoOrientation] as? NSNumber)?.uint32Value
        guard CVPixelBufferGetHeight(buffer) > CVPixelBufferGetWidth(buffer),
              orientation == nil || orientation == CGImagePropertyOrientation.up.rawValue else {
            output.finish()
            return
        }
        let image = CIImage(cvPixelBuffer: buffer)
        output.yield(renderer.createCGImage(image, from: image.extent))
    }
}
#endif
