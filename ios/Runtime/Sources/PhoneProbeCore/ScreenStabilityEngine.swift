import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Ultra-fast (<1 ms) downsampled grayscale viewport snapshot excluding the Dynamic Island / status bar
/// and bottom Home Indicator bar. Used for animation/settle detection and visual-state hashing.
public struct ViewportSample: Equatable, Sendable {
    public static let width = 32
    public static let height = 64
    public static let tileCols = 4
    public static let tileRows = 8 // 32 tiles of 8x8 pixels each

    public let pixels: [UInt8] // width * height grayscale luminance
    public let visualHash: UInt64

    public init(pixels: [UInt8]) {
        precondition(pixels.count == Self.width * Self.height, "ViewportSample requires \(Self.width * Self.height) bytes")
        self.pixels = pixels
        self.visualHash = Self.computePerceptualHash(pixels)
    }

    /// Quantized FNV-1a hash (top 4 bits per pixel, 2x2 averaged) so single-LSB compression jitter doesn't break equality.
    private static func computePerceptualHash(_ p: [UInt8]) -> UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        for ty in stride(from: 0, to: height, by: 2) {
            for tx in stride(from: 0, to: width, by: 2) {
                let i0 = ty * width + tx
                let avg = (Int(p[i0]) + Int(p[i0 + 1]) + Int(p[i0 + width]) + Int(p[i0 + width + 1])) >> 2
                let q = UInt64(avg >> 4) // 16 luminance levels
                h ^= q
                h &*= 1_099_511_628_211
            }
        }
        return h
    }

    #if canImport(CoreGraphics)
    /// Samples the app viewport (`y in [0.065, 0.965]`) into a 32x64 grayscale buffer in <1 ms.
    public static func from(_ image: CGImage) -> ViewportSample? {
        let w = Double(image.width)
        let h = Double(image.height)
        guard w > 0, h > 0 else { return nil }
        // Exclude top Dynamic Island / status bar (6.5%) and bottom home indicator (3.5%).
        let region = CGRect(x: 0, y: h * 0.065, width: w, height: h * 0.90).integral
        guard let crop = image.cropping(to: region) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? ViewportSample(pixels: pixels) : nil
    }
    #endif
}

/// Regional difference metrics between two viewport samples.
public struct ViewportDiff: Equatable, Sendable {
    /// Mean normalized L1 difference across the entire viewport (0.0 ... 1.0).
    public let meanL1: Double
    /// Maximum normalized L1 difference across any single 8x8 tile (catches small visual-only toggles!).
    public let maxTileL1: Double
    /// Fraction of the 32 tiles whose local L1 exceeded `tileActiveThreshold` (0.0 ... 1.0).
    public let activeTileFraction: Double

    public static let tileActiveThreshold = 0.018

    public static func between(_ a: ViewportSample, _ b: ViewportSample) -> ViewportDiff {
        let tileW = ViewportSample.width / ViewportSample.tileCols   // 8
        let tileH = ViewportSample.height / ViewportSample.tileRows  // 8
        let tilePixels = Double(tileW * tileH)                        // 64
        let tileCount = ViewportSample.tileCols * ViewportSample.tileRows

        var totalSum = 0.0
        var maxTile = 0.0
        var activeTiles = 0

        for tr in 0..<ViewportSample.tileRows {
            for tc in 0..<ViewportSample.tileCols {
                var tileSum = 0.0
                let y0 = tr * tileH
                let x0 = tc * tileW
                for dy in 0..<tileH {
                    let row = (y0 + dy) * ViewportSample.width + x0
                    for dx in 0..<tileW {
                        let d = abs(Int(a.pixels[row + dx]) - Int(b.pixels[row + dx]))
                        tileSum += Double(d) / 255.0
                    }
                }
                let tileMean = tileSum / tilePixels
                totalSum += tileSum
                if tileMean > maxTile { maxTile = tileMean }
                if tileMean >= tileActiveThreshold { activeTiles += 1 }
            }
        }

        let mean = totalSum / Double(ViewportSample.width * ViewportSample.height)
        return ViewportDiff(
            meanL1: mean,
            maxTileL1: maxTile,
            activeTileFraction: Double(activeTiles) / Double(tileCount)
        )
    }

    /// True if ANY meaningful UI change occurred (including a single toggle switch or icon flip with 0 OCR change).
    public var hasMeaningfulChange: Bool {
        maxTileL1 >= 0.032 || meanL1 >= 0.006
    }

    /// True if frame-to-frame motion has effectively stopped across the viewport.
    public var isQuiet: Bool {
        meanL1 < 0.005 && activeTileFraction < 0.10
    }

    /// True if only a localized region (e.g., spinner, cursor, small video box) is moving while the rest of the UI is static.
    public var isLocalizedMotionOnly: Bool {
        activeTileFraction > 0 && activeTileFraction <= 0.32 && meanL1 < 0.025
    }
}

/// Pure, clock-injected visual-settle state machine (zero hardcoded sleeps, zero OCR polling).
/// Ensures mid-animation / blurry transition frames are never consumed, while returning immediately
/// once consecutive frames visually settle (or gracefully if localized animation continues).
public struct ScreenSettleTracker: Sendable {
    public enum ActionKind: Sendable {
        case appLaunch
        case tapOrGesture
        case typeOrKey
    }

    public enum SettleReason: String, Equatable, Sendable {
        case visuallyStable
        case localizedMotionSettled
        case noVisualChange
        case maxCeilingReached
    }

    public enum State: Equatable, Sendable {
        case waitingForChange
        case animating
        case settled(SettleReason)
    }

    public struct Policy: Sendable {
        /// Minimum time to wait for the first pixel change after an action before concluding no visual change occurred.
        public let firstChangeBudgetSec: Double
        /// Minimum number of fresh post-action frames observed before declaring `.noVisualChange`
        /// (prevents false no-change verdicts when capture cadence is 2-4 FPS, ~350-450 ms/frame).
        public let minFramesBeforeNoChange: Int
        /// Continuous quiet duration required after motion begins to declare the screen settled.
        /// Adapts automatically to both fast (15 FPS) and slow (2.5 FPS) capture streams:
        /// at 15 FPS -> ~3-4 quiet frames; at 2.5 FPS (~400 ms/frame) -> 1 quiet frame!
        public let requiredQuietDurationSec: Double
        /// How long localized motion (e.g., spinner/video) must remain localized before accepting the surrounding UI as settled.
        public let localizedMotionGraceSec: Double
        /// Absolute upper bound so a full-screen video or continuous game animation never hangs forever.
        public let maxTotalSec: Double

        public static func forAction(_ kind: ActionKind) -> Policy {
            switch kind {
            case .appLaunch:
                return Policy(
                    firstChangeBudgetSec: 1.35,
                    minFramesBeforeNoChange: 2,
                    requiredQuietDurationSec: 0.28,
                    localizedMotionGraceSec: 0.35,
                    maxTotalSec: 2.20
                )
            case .tapOrGesture:
                return Policy(
                    firstChangeBudgetSec: 0.78,
                    minFramesBeforeNoChange: 2,
                    requiredQuietDurationSec: 0.22,
                    localizedMotionGraceSec: 0.30,
                    maxTotalSec: 1.45
                )
            case .typeOrKey:
                return Policy(
                    firstChangeBudgetSec: 0.55,
                    minFramesBeforeNoChange: 1,
                    requiredQuietDurationSec: 0.14,
                    localizedMotionGraceSec: 0.25,
                    maxTotalSec: 1.00
                )
            }
        }
    }

    public let policy: Policy
    public let before: ViewportSample
    public let startedAt: Double

    public private(set) var state: State = .waitingForChange
    public private(set) var firstChangeAt: Double?
    public private(set) var settledAt: Double?
    public private(set) var framesObserved = 0
    public private(set) var didChangeFromBefore = false
    public private(set) var lastSample: ViewportSample
    public private(set) var peakDiffFromBefore: Double = 0

    private var quietSince: Double?
    private var lastFrameAt: Double
    private var localizedSince: Double?

    public init(before: ViewportSample, action: ActionKind, startedAt: Double) {
        self.policy = Policy.forAction(action)
        self.before = before
        self.lastSample = before
        self.startedAt = startedAt
        self.lastFrameAt = startedAt
    }

    public var isSettled: Bool {
        if case .settled = state { return true }
        return false
    }

    /// Feed a newly captured frame at monotonic time `now`. Returns the updated state.
    @discardableResult
    public mutating func ingest(_ sample: ViewportSample, at now: Double) -> State {
        guard !isSettled else { return state }
        framesObserved += 1
        let elapsed = max(0, now - startedAt)
        let prevAt = lastFrameAt
        let fromBefore = ViewportDiff.between(before, sample)
        let fromPrev = ViewportDiff.between(lastSample, sample)
        lastSample = sample
        lastFrameAt = now
        if fromBefore.meanL1 > peakDiffFromBefore { peakDiffFromBefore = fromBefore.meanL1 }

        if fromBefore.hasMeaningfulChange {
            didChangeFromBefore = true
            if firstChangeAt == nil { firstChangeAt = now }
        }

        switch state {
        case .waitingForChange:
            if didChangeFromBefore {
                state = .animating
                quietSince = nil
                localizedSince = nil
            } else if elapsed >= policy.firstChangeBudgetSec && framesObserved >= policy.minFramesBeforeNoChange {
                settledAt = now
                state = .settled(.noVisualChange)
            } else if elapsed >= policy.maxTotalSec {
                settledAt = now
                state = .settled(.noVisualChange)
            }

        case .animating:
            if fromPrev.isQuiet {
                // Start quiet clock at the previous frame's timestamp (when the UI first reached this static state).
                let start = quietSince ?? prevAt
                quietSince = start
                localizedSince = nil
                if now - start >= policy.requiredQuietDurationSec {
                    settledAt = now
                    state = .settled(.visuallyStable)
                }
            } else if fromPrev.isLocalizedMotionOnly {
                quietSince = nil
                if let since = localizedSince {
                    if now - since >= policy.localizedMotionGraceSec {
                        settledAt = now
                        state = .settled(.localizedMotionSettled)
                    }
                } else {
                    localizedSince = prevAt
                }
            } else {
                // Full-screen transition still in flight (e.g., iOS zoom/slide animation)
                quietSince = nil
                localizedSince = nil
            }

            if !isSettled && elapsed >= policy.maxTotalSec {
                settledAt = now
                state = .settled(.maxCeilingReached)
            }

        case .settled:
            break
        }

        return state
    }

    /// Advance timeout even if no new frames arrived (e.g., static screen with paused stream).
    @discardableResult
    public mutating func tick(at now: Double) -> State {
        guard !isSettled else { return state }
        let elapsed = max(0, now - startedAt)
        switch state {
        case .waitingForChange:
            if (elapsed >= policy.firstChangeBudgetSec && framesObserved >= policy.minFramesBeforeNoChange)
                || elapsed >= policy.maxTotalSec {
                settledAt = now
                state = .settled(.noVisualChange)
            }
        case .animating:
            if elapsed >= policy.maxTotalSec {
                settledAt = now
                state = .settled(.maxCeilingReached)
            }
        case .settled:
            break
        }
        return state
    }
}
