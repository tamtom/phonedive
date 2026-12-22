import Foundation
import UIKit

/// A log file that survives a relaunch: `Documents/phonedive.log` (the previous run is in `phonedive.prev.log`).
/// Copy it to the Mac with `tools/iphone.sh pdlog`.
/// It also runs a watchdog thread: when the main thread does not answer for 2 s, it writes a HANG line.
final class DiagnosticsLog: @unchecked Sendable {
    static let shared = DiagnosticsLog()

    private let queue = DispatchQueue(label: "app.phonedive.diagnostics", qos: .utility)
    private var handle: FileHandle?
    private var written = 0
    private var started = false
    private let maxBytes = 4_000_000
    private let url: URL
    private let prevURL: URL
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("phonedive.log")
        prevURL = docs.appendingPathComponent("phonedive.prev.log")
        let fm = FileManager.default
        try? fm.removeItem(at: prevURL)
        try? fm.moveItem(at: url, to: prevURL)
        fm.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        traceDir = docs.appendingPathComponent("trace", isDirectory: true)
        let prevTrace = docs.appendingPathComponent("trace.prev", isDirectory: true)
        try? fm.removeItem(at: prevTrace)
        try? fm.moveItem(at: traceDir, to: prevTrace)
        #if DEBUG
        try? fm.createDirectory(at: traceDir, withIntermediateDirectories: true)
        #else
        // Remove what an older version saved.
        try? fm.removeItem(at: prevTrace)
        try? fm.removeItem(at: docs.appendingPathComponent("stt", isDirectory: true))
        #endif
    }

    // MARK: - Action trace

    /// `Documents/trace/`: every frame sent to the model (JPEG) and every full tool call and result (text).
    /// The file names start with one shared counter, so the files sort in the order of the events.
    /// The previous run is in `trace.prev/`. Copy it to the Mac with `tools/iphone.sh pdtrace`.
    private let traceDir: URL
    private var traceSeq = 0
    /// Only a debug build saves screen pictures. A public build keeps them in memory and never on disk.
    #if DEBUG
    private let maxTraceFiles = 300
    #else
    private let maxTraceFiles = 0
    #endif

    /// Saves one frame that went to the model, and writes a log line that names the file.
    func traceFrame(base64: String, tag: String) {
        queue.async { [self] in
            guard traceSeq < maxTraceFiles, let data = Data(base64Encoded: base64) else { return }
            traceSeq += 1
            let name = String(format: "%04d-frame-%@.jpg", traceSeq, tag)
            try? data.write(to: traceDir.appendingPathComponent(name))
            writeNow("trace: \(name) (\(data.count / 1024) KB)")
        }
    }

    /// Saves a full text (a tool call, a tool result, a prompt) that the log line shortens.
    func traceText(_ tag: String, _ text: String) {
        queue.async { [self] in
            guard traceSeq < maxTraceFiles else { return }
            traceSeq += 1
            let name = String(format: "%04d-%@.txt", traceSeq, tag)
            try? text.data(using: .utf8)?.write(to: traceDir.appendingPathComponent(name))
            writeNow("trace: \(name) (\(text.count) chars)")
        }
    }

    /// Starts the file, the main-thread watchdog and the lifecycle observers. Call it once at launch.
    func start() {
        guard !started else { return }
        started = true
        let info = Bundle.main.infoDictionary
        write("=== launch: PhoneDive \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")), pid \(getpid()), memory \(Self.footprintMB()) MB")
        startWatchdog()
        let nc = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "app: background"),
            (UIApplication.willEnterForegroundNotification, "app: foreground"),
            (UIApplication.didReceiveMemoryWarningNotification, "app: MEMORY WARNING"),
            (UIApplication.willTerminateNotification, "app: will terminate"),
        ]
        for (name, text) in events {
            nc.addObserver(forName: name, object: nil, queue: nil) { _ in
                DiagnosticsLog.shared.write("\(text), memory \(Self.footprintMB()) MB")
            }
        }
    }

    func write(_ line: String) {
        let now = Date()
        queue.async { [self] in writeNow(line, at: now) }
    }

    /// Call only on `queue`.
    private func writeNow(_ line: String, at now: Date = Date()) {
        do {
            let text = "[\(stamp.string(from: now))] \(line)\n"
            guard let data = text.data(using: .utf8), let handle else { return }
            if written > maxBytes {
                try? handle.truncate(atOffset: 0)
                written = 0
            }
            handle.write(data)
            written += data.count
        }
    }

    // MARK: - Main-thread watchdog

    private func startWatchdog() {
        let thread = Thread { [self] in
            var lastMemoryLog = Date.distantPast
            while true {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 2) == .timedOut {
                    let start = Date().addingTimeInterval(-2)
                    write("HANG: the main thread did not answer for 2 s, memory \(Self.footprintMB()) MB")
                    answered.wait()
                    let seconds = Date().timeIntervalSince(start)
                    write(String(format: "HANG END: the main thread was blocked for about %.1f s", seconds))
                }
                if Date().timeIntervalSince(lastMemoryLog) > 30 {
                    lastMemoryLog = Date()
                    write("memory: \(Self.footprintMB()) MB")
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        thread.name = "PhoneDive watchdog"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// The physical memory footprint of the app, the value that iOS uses for jetsam limits.
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Int(info.phys_footprint / 1_048_576)
    }
}
