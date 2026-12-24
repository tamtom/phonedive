import CoreGraphics
import CoreImage
import CoreVideo
import SwiftUI
import UIKit

/// On-device local speed and control benchmark (adapted from Mobile Dive `SpeedCheck.swift`).
/// Runs strictly against its own views with zero AI account or network traffic.
/// Launch directly from Xcode/devicectl via `-selfcheck speed` or from PairingSheet when controls are live.
struct SpeedCheckSheet: View {
    @Bindable var agent: PhoneDiveAgent
    @Environment(\.dismiss) private var dismiss
    @State private var report: [String] = []
    @State private var running = false
    @State private var copied = false

    private func t(_ key: String) -> String { agent.loc(key) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                SpeedCheckHost(agent: agent, running: $running) { lines in
                    report = lines
                }
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white, lineWidth: 1.2))
                .shadow(color: DivePalette.ink.opacity(0.07), radius: 14, y: 6)

                HStack(spacing: 10) {
                    Button {
                        running = true
                    } label: {
                        Label(running ? t("speedcheck.running") : t("speedcheck.run"), systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .buttonStyle(DiveButtonStyle(.primary))
                    .disabled(running || !agent.controller.isReady)

                    Button {
                        UIPasteboard.general.setItems(
                            [["public.utf8-plain-text": report.joined(separator: "\n")]],
                            options: [.localOnly: true]
                        )
                        copied = true
                    } label: {
                        Label(copied ? t("fault.report_copied") : t("help.copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .background(Color.white.opacity(0.92), in: Capsule())
                            .overlay(Capsule().stroke(DivePalette.hairline, lineWidth: 1))
                            .foregroundStyle(DivePalette.ink)
                    }
                    .buttonStyle(.plain)
                    .disabled(report.isEmpty)
                }

                ScrollView {
                    Text(report.isEmpty ? t("speedcheck.ready") : report.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .foregroundStyle(DivePalette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(14)
                }
                .diveCard(radius: 20)
            }
            .padding(16)
            .background { DiveSky(calm: true) }
            .foregroundStyle(DivePalette.ink)
            .navigationTitle(t("speedcheck.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                }
            }
            .preferredColorScheme(.light)
            .tint(DivePalette.skyBlue)
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("speed") && agent.controller.isReady {
                running = true
            }
        }
    }
}

private struct SpeedCheckHost: UIViewControllerRepresentable {
    let agent: PhoneDiveAgent
    @Binding var running: Bool
    let onUpdate: ([String]) -> Void

    func makeUIViewController(context: Context) -> SpeedCheckController {
        SpeedCheckController(agent: agent) { lines, done in
            onUpdate(lines)
            if done { running = false }
        }
    }

    func updateUIViewController(_ controller: SpeedCheckController, context: Context) {
        if running && !controller.isRunning {
            controller.start()
        }
    }
}

@MainActor
private final class SpeedCheckController: UIViewController, UIScrollViewDelegate {
    private let agent: PhoneDiveAgent
    private let onUpdate: ([String], Bool) -> Void
    private var stage: UIView?
    private var lines: [String] = []
    private var presses: [Double] = []
    private var releasedY: CGFloat?
    private var runTask: Task<Void, Never>?
    private(set) var isRunning = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(agent: PhoneDiveAgent, onUpdate: @escaping ([String], Bool) -> Void) {
        self.agent = agent
        self.onUpdate = onUpdate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.94, green: 0.97, blue: 1.0, alpha: 0.94)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        runTask?.cancel()
        isRunning = false
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lines = ["PhoneDive \(DiagnosticsReport.appVersion) · \(DiagnosticsReport.deviceLine)"]
        onUpdate(lines, false)
        runTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.stage?.removeFromSuperview()
                self.isRunning = false
                self.onUpdate(self.lines, true)
            }
            guard self.agent.controller.isReady else {
                self.record("error: controls not connected")
                return
            }
            await self.runTaps()
            guard !Task.isCancelled else { return }
            await self.runScrolls()
            guard !Task.isCancelled else { return }
            await self.runTyping()
            guard !Task.isCancelled else { return }
            await self.runFrames()
        }
    }

    private func record(_ text: String) {
        lines.append(text)
        onUpdate(lines, false)
    }

    private func spread(_ seconds: [Double]) -> String {
        let sorted = seconds.sorted()
        guard !sorted.isEmpty else { return "none" }
        func ms(_ p: Double) -> String {
            let idx = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * p)) - 1))
            return String(format: "%.1f", sorted[idx] * 1000)
        }
        return "median \(ms(0.5))ms · p95 \(ms(0.95))ms · max \(ms(1))ms (n=\(sorted.count))"
    }

    private func display(_ next: UIView) {
        stage?.removeFromSuperview()
        next.frame = view.bounds
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next)
        stage = next
    }

    private func normalizedCenter(of target: UIView) -> (Double, Double)? {
        guard let window = view.window else { return nil }
        let p = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: window)
        let size = window.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        return (p.x / size.width, p.y / size.height)
    }

    private func pause(_ ms: Int) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    private func runTaps() async {
        let board = UIView()
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Speed target"
        let button = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.presses.append(self.now)
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        board.addSubview(button)
        display(board)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: board.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: board.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 200),
            button.heightAnchor.constraint(equalToConstant: 64),
        ])
        await pause(250)
        guard let (x, y) = normalizedCenter(of: button) else { record("tap: target unavailable"); return }

        var landed: [Double] = []
        var missed = 0
        for _ in 0..<8 {
            presses.removeAll()
            let t0 = now
            let ok = await agent.controller.performSelfTestTap(normalizedX: x, normalizedY: y)
            let limit = now + 0.6
            while presses.isEmpty && now < limit { await pause(5) }
            if ok, let first = presses.first {
                let dt = first - t0
                landed.append(dt)
                agent.appendLog("PD_METRIC test_tap_ms=\(Int(dt * 1000)) ok=1")
            } else {
                missed += 1
                agent.appendLog("PD_METRIC test_tap_ms=\(Int((now - t0) * 1000)) ok=0")
            }
            await pause(90)
        }
        record("tap: \(spread(landed)), missed=\(missed)")

        presses.removeAll()
        let burstStart = now
        for _ in 0..<8 { _ = await agent.controller.performSelfTestTap(normalizedX: x, normalizedY: y) }
        let burstMs = Int((now - burstStart) * 1000)
        await pause(280)
        record("tapBurst: \(presses.count)/8 in \(burstMs)ms")
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        releasedY = scrollView.contentOffset.y
    }

    private func runScrolls() async {
        let scroll = UIScrollView()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        for i in 1...180 {
            let lbl = UILabel()
            lbl.text = "Row \(i) · PhoneDive speed check"
            lbl.textColor = .secondaryLabel
            lbl.font = .systemFont(ofSize: 16)
            stack.addArrangedSubview(lbl)
        }
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -12),
        ])
        scroll.delegate = self
        display(scroll)
        await pause(250)
        guard let window = view.window else { return }
        let frame = scroll.convert(scroll.bounds, to: window)
        let size = window.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let cx = frame.midX / size.width

        for (label, frac) in [("Small", 0.25), ("Medium", 0.50), ("Large", 0.78)] {
            scroll.setContentOffset(CGPoint(x: 0, y: 1200), animated: false)
            await pause(140)
            let y1 = (frame.minY + frame.height * (0.5 + frac / 2)) / size.height
            let y2 = (frame.minY + frame.height * (0.5 - frac / 2)) / size.height
            releasedY = nil
            let before = scroll.contentOffset.y
            let t0 = now
            _ = await agent.controller.performSkydiveGesture(.drag(cx, y1, cx, y2, 0.16))
            let callMs = Int((now - t0) * 1000)
            await pause(60)
            let lift = releasedY ?? scroll.contentOffset.y
            await pause(800)
            let settled = scroll.contentOffset.y
            record("scroll\(label): dispatch=\(callMs)ms · moved=\(Int(abs(settled - before)))pt · drift=\(Int(abs(settled - lift)))pt")
        }
        scroll.delegate = nil
    }

    private func runTyping() async {
        let board = UIView()
        let field = UITextView()
        field.font = .systemFont(ofSize: 17)
        field.textColor = UIColor(red: 0.047, green: 0.118, blue: 0.220, alpha: 1)
        field.backgroundColor = UIColor.white
        field.layer.cornerRadius = 12
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor(red: 0.047, green: 0.118, blue: 0.220, alpha: 0.12).cgColor
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.translatesAutoresizingMaskIntoConstraints = false
        board.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: board.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: board.trailingAnchor, constant: -12),
            field.topAnchor.constraint(equalTo: board.topAnchor, constant: 16),
            field.heightAnchor.constraint(equalToConstant: 120),
        ])
        display(board)
        field.becomeFirstResponder()
        await pause(450)
        let sample = "Best pizza near me? 24/7 Hello World 1234567890"
        field.text = ""
        let t0 = now
        _ = await agent.controller.performSkydiveGesture(.text(sample))
        let sentMs = Int((now - t0) * 1000)
        let limit = now + 4.0
        while field.text.count < sample.count && now < limit { await pause(10) }
        let shownMs = Int((now - t0) * 1000)
        record("typing: sent=\(sentMs)ms · shown=\(shownMs)ms · exact=\(field.text == sample)")
        field.resignFirstResponder()
        await pause(150)
    }

    private func runFrames() async {
        let width = 706, height = 1536
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        guard let screen = made, CVPixelBufferLockBaseAddress(screen, []) == kCVReturnSuccess else {
            record("frames: unavailable")
            return
        }
        let stride = CVPixelBufferGetBytesPerRow(screen)
        if let base = CVPixelBufferGetBaseAddress(screen)?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<height {
                for x in 0..<stride { base[y * stride + x] = UInt8(truncatingIfNeeded: (x / 24) * 31 ^ (y / 18) * 57) }
            }
        }
        CVPixelBufferUnlockBaseAddress(screen, [])

        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let renderer = SkydiveScreenRenderer(width: width, height: height)
        var convert: [Double] = [], contrast: [Double] = [], prepare: [Double] = []
        for _ in 0..<10 {
            var t = now
            let source = CIImage(cvPixelBuffer: screen)
            guard let img = context.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: space) else { continue }
            convert.append(now - t); t = now
            _ = SkydiveScreenFit.hasContrast(img)
            contrast.append(now - t); t = now
            _ = await renderer.prepare(img, time: Date(), compareWith: nil)
            prepare.append(now - t)
        }
        record("frameConvert: \(spread(convert))")
        record("frameContrast: \(spread(contrast))")
        record("framePrepare: \(spread(prepare))")
    }
}
