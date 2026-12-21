import Testing
@testable import PhoneProbeCore

private func makeSolidSample(_ luminance: UInt8) -> ViewportSample {
    ViewportSample(pixels: [UInt8](repeating: luminance, count: ViewportSample.width * ViewportSample.height))
}

private func makeTileModifiedSample(base: UInt8, tiles: [(col: Int, row: Int, value: UInt8)]) -> ViewportSample {
    var pixels = [UInt8](repeating: base, count: ViewportSample.width * ViewportSample.height)
    let tileW = ViewportSample.width / ViewportSample.tileCols
    let tileH = ViewportSample.height / ViewportSample.tileRows
    for (col, row, value) in tiles {
        for dy in 0..<tileH {
            let y = row * tileH + dy
            for dx in 0..<tileW {
                pixels[y * ViewportSample.width + (col * tileW + dx)] = value
            }
        }
    }
    return ViewportSample(pixels: pixels)
}

@Test func settleTrackerCompletesFastOnInstantTapChangeAtHighFPS() {
    let before = makeSolidSample(20)
    let after = makeSolidSample(200)
    var tracker = ScreenSettleTracker(before: before, action: .tapOrGesture, startedAt: 10.0)

    // At 15 FPS (65 ms cadence), requires 220 ms of quiet duration (~4 quiet frames).
    #expect(tracker.ingest(after, at: 10.065) == .animating)
    #expect(tracker.didChangeFromBefore)
    #expect(tracker.firstChangeAt == 10.065)

    #expect(tracker.ingest(after, at: 10.130) == .animating)
    #expect(tracker.ingest(after, at: 10.195) == .animating)
    #expect(tracker.ingest(after, at: 10.260) == .animating)
    #expect(tracker.ingest(after, at: 10.325) == .settled(.visuallyStable))
    #expect(tracker.settledAt == 10.325)
}

@Test func settleTrackerAdaptsToReal2Point5FpsCaptureCadence() {
    let before = makeSolidSample(20)
    let after = makeSolidSample(200)
    var tracker = ScreenSettleTracker(before: before, action: .tapOrGesture, startedAt: 0.0)

    // At ~2.5 FPS (400 ms per frame), a single matching second frame already proves 400 ms >= 220 ms of stillness!
    #expect(tracker.ingest(after, at: 0.400) == .animating)
    #expect(tracker.ingest(after, at: 0.800) == .settled(.visuallyStable))
    #expect(tracker.settledAt == 0.800)
}

@Test func settleTrackerNeverConsumesMidAnimationFrames() {
    let before = makeSolidSample(10)
    var tracker = ScreenSettleTracker(before: before, action: .appLaunch, startedAt: 0.0)

    // Simulate a 390 ms full-screen zoom/fade transition (6 frames at 65 ms cadence).
    let transitionValues: [UInt8] = [40, 80, 120, 160, 200, 235]
    for (idx, lum) in transitionValues.enumerated() {
        let t = Double(idx + 1) * 0.065
        let state = tracker.ingest(makeSolidSample(lum), at: t)
        #expect(state == .animating, "Must stay .animating during frame \(idx + 1)")
    }

    // Now the destination screen is fully drawn and static across >= 280 ms (5 quiet frames at 65 ms).
    let finalFrame = makeSolidSample(235)
    #expect(tracker.ingest(finalFrame, at: 0.455) == .animating)
    #expect(tracker.ingest(finalFrame, at: 0.520) == .animating)
    #expect(tracker.ingest(finalFrame, at: 0.585) == .animating)
    #expect(tracker.ingest(finalFrame, at: 0.650) == .animating)
    #expect(tracker.ingest(finalFrame, at: 0.715) == .settled(.visuallyStable))
    #expect(tracker.didChangeFromBefore)
}

@Test func settleTrackerDetectsSmallVisualOnlyToggleWithZeroOCRChange() {
    let before = makeSolidSample(30)
    // Flip a single 8x8 tile (1/32 of viewport = ~3.1% area, e.g. an iOS switch toggle)
    // Even if whole-frame meanL1 is small, maxTileL1 catches it.
    let toggled = makeTileModifiedSample(base: 30, tiles: [(col: 3, row: 2, value: 180)])
    let diff = ViewportDiff.between(before, toggled)
    #expect(diff.maxTileL1 > 0.50)
    #expect(diff.hasMeaningfulChange)

    var tracker = ScreenSettleTracker(before: before, action: .tapOrGesture, startedAt: 1.0)
    #expect(tracker.ingest(toggled, at: 1.350) == .animating)
    #expect(tracker.ingest(toggled, at: 1.700) == .settled(.visuallyStable))
    #expect(tracker.didChangeFromBefore)
}

@Test func settleTrackerSettlesCleanlyUnderLocalizedSpinnerMotion() {
    let before = makeSolidSample(20)
    var tracker = ScreenSettleTracker(before: before, action: .tapOrGesture, startedAt: 0.0)

    // Initial page transition settles to base 160, except 1 tile (a loading spinner) keeps changing every frame.
    let frame1 = makeTileModifiedSample(base: 160, tiles: [(col: 1, row: 3, value: 40)])
    #expect(tracker.ingest(frame1, at: 0.065) == .animating)

    var settled = false
    for i in 2...10 {
        let spinnerVal: UInt8 = (i % 2 == 0) ? 240 : 40
        let f = makeTileModifiedSample(base: 160, tiles: [(col: 1, row: 3, value: spinnerVal)])
        let state = tracker.ingest(f, at: Double(i) * 0.065)
        if state == .settled(.localizedMotionSettled) {
            settled = true
            break
        }
    }
    #expect(settled)
    #expect((tracker.settledAt ?? 99) < tracker.policy.maxTotalSec)
}

@Test func settleTrackerExitsQuicklyOnNoVisualChangeAfterMinFrames() {
    let before = makeSolidSample(50)
    var tracker = ScreenSettleTracker(before: before, action: .tapOrGesture, startedAt: 5.0)

    // Must not declare noVisualChange before minFramesBeforeNoChange (2) even if budget passes on 1 frame.
    #expect(tracker.ingest(before, at: 5.400) == .waitingForChange)
    #expect(tracker.ingest(before, at: 5.800) == .settled(.noVisualChange))
    #expect(!tracker.didChangeFromBefore)
}

@Test func settleTrackerTickAdvancesTimeoutWithoutFrames() {
    let before = makeSolidSample(50)
    var tracker = ScreenSettleTracker(before: before, action: .typeOrKey, startedAt: 2.0)

    #expect(tracker.tick(at: 2.50) == .waitingForChange)
    #expect(tracker.tick(at: 3.05) == .settled(.noVisualChange))
}

@Test func loopGuardAllowsRepeatedIdenticalCommandsWhenScreenProgresses() {
    var guardEngine = LoopProgressGuard(maxNoOpRepeats: 2)

    // Calculator "7" -> "7" (same coordinates, visual hash changes each time)
    #expect(guardEngine.evaluateBefore(command: "tap 165 570", currentHash: 100) == .allow)
    #expect(guardEngine.recordAfter(command: "tap 165 570", beforeHash: 100, afterHash: 101, visuallyChanged: true) == .allow)
    #expect(guardEngine.evaluateBefore(command: "tap 165 570", currentHash: 101) == .allow)
    #expect(guardEngine.recordAfter(command: "tap 165 570", beforeHash: 101, afterHash: 102, visuallyChanged: true) == .allow)

    // Consecutive "scroll down" commands while scrolling a long list
    for i in 0..<5 {
        let hBefore = UInt64(200 + i)
        let hAfter = UInt64(201 + i)
        #expect(guardEngine.evaluateBefore(command: "scroll down", currentHash: hBefore) == .allow)
        #expect(guardEngine.recordAfter(command: "scroll down", beforeHash: hBefore, afterHash: hAfter, visuallyChanged: true) == .allow)
    }
}

@Test func loopGuardHasNoArbitraryGlobalStepCapForRealProgress() {
    var guardEngine = LoopProgressGuard(maxNoOpRepeats: 2)
    for step in 0..<25 {
        let cmd = "tap #\(step + 1)"
        let hBefore = UInt64(1000 + step)
        let hAfter = UInt64(1001 + step)
        #expect(guardEngine.evaluateBefore(command: cmd, currentHash: hBefore) == .allow)
        #expect(guardEngine.recordAfter(command: cmd, beforeHash: hBefore, afterHash: hAfter, visuallyChanged: true) == .allow)
    }
    #expect(guardEngine.stepCount == 25)
}

@Test func loopGuardCatchesRepeatedNoOpStagnation() {
    var guardEngine = LoopProgressGuard(maxNoOpRepeats: 2)

    // First failed no-op is allowed (maybe focus/transient miss)
    #expect(guardEngine.evaluateBefore(command: "tap 500 500", currentHash: 42) == .allow)
    #expect(guardEngine.recordAfter(command: "tap 500 500", beforeHash: 42, afterHash: 42, visuallyChanged: false) == .allow)

    // Second identical no-op triggers stagnation immediately
    #expect(guardEngine.recordAfter(command: "tap 500 500", beforeHash: 42, afterHash: 42, visuallyChanged: false)
            == .stagnantNoOp(repeats: 2, command: "tap 500 500"))
    // And a third attempt is blocked BEFORE running
    #expect(guardEngine.evaluateBefore(command: "tap 500 500", currentHash: 42)
            == .stagnantNoOp(repeats: 2, command: "tap 500 500"))
}

@Test func loopGuardCatchesTwoCycleOscillation() {
    var guardEngine = LoopProgressGuard(maxNoOpRepeats: 2)
    let hA: UInt64 = 111
    let hB: UInt64 = 222

    #expect(guardEngine.recordAfter(command: "tap #1", beforeHash: hA, afterHash: hB, visuallyChanged: true) == .allow)
    #expect(guardEngine.recordAfter(command: "back", beforeHash: hB, afterHash: hA, visuallyChanged: true) == .allow)
    #expect(guardEngine.recordAfter(command: "tap #1", beforeHash: hA, afterHash: hB, visuallyChanged: true) == .allow)
    #expect(guardEngine.recordAfter(command: "back", beforeHash: hB, afterHash: hA, visuallyChanged: true) == .oscillating(cycleLength: 2))
}
