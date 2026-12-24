import CoreGraphics
import Foundation
import XCTest
@testable import PhoneDiveLogic

final class SkydiveProtocolTests: XCTestCase {

    func testGestureReplay() throws {
        let drag = ["type": "computer.drag", "button": "left"]
        let release = ["type": "computer.release"]
        let scroll: [String: Any] = ["type": "computer.scroll", "dy": -20]
        func move(_ y: Double) -> [String: Any] { ["type": "computer.move", "x": 360, "y": y] }
        func replay(_ steps: [[String: Any]], _ elapsed: Double = 0) throws -> SkydiveAction {
            var cursor = SkydiveCursor(width: 720, height: 1280)
            for step in steps.dropLast() { _ = try cursor.decode(step, now: 1) }
            guard case let .action(action) = try cursor.decode(steps.last!, now: 1 + elapsed) else {
                throw SkydiveCursor.Invalid.order
            }
            return action
        }
        func check(_ steps: [[String: Any]], _ start: Double, _ end: Double, _ dt: Double = 0) throws {
            guard case let .drag(a, b, _) = try replay(steps, dt) else { return XCTFail("Expected a stroke") }
            XCTAssertEqual(a.y, start, accuracy: 0.001)
            XCTAssertEqual(b.y, end, accuracy: 0.001)
        }
        try check([scroll], 0.85, 0.15)
        try check([move(512), scroll], 0.53, 0.12)
        try check([move(512), scroll], 0.85, 0.15, 2.1)
        try check([move(256), ["type": "computer.scroll", "dx": -20]], 0.2, 0.2)
        try check([move(640), ["type": "computer.scroll", "dy": 120]], 0.453125, 0.546875)
        let path = [move(915.2), drag, move(293.12), release]
        try check(path, 0.84, 0.12, 0.05)
        try check(path, 0.715, 0.229, 0.5)
        let p = CGPoint(x: 0.5, y: 0.25)
        XCTAssertEqual(try replay([move(320), drag, release], 1.6), .hold(p, 1.6))
        XCTAssertEqual(try replay([["type": "computer.hold", "x": 360, "y": 320], release], 1), .hold(p, 1))
        XCTAssertThrowsError(try replay([move(320), drag, release], 7))
        XCTAssertThrowsError(try replay([["type": "computer.click", "x": 720, "y": 300]]))

        // Short, diagonal, and bottom-edge drags stay precise and never collapse to zero length.
        try check([move(768), drag, move(512), release], 0.6, 0.4, 0.05)
        try check([["type": "computer.move", "x": 288, "y": 915.2], drag, ["type": "computer.move", "x": 432, "y": 293.12], release], 0.715, 0.229, 0.05)
        try check([move(1254.4), drag, move(1203.2), release], 0.955, 0.94, 0.1)
        let horizEdge = try replay([["type": "computer.move", "x": 216, "y": 1254.4], drag, ["type": "computer.move", "x": 504, "y": 1254.4], release], 0.1)
        XCTAssertTrue(horizEdge.phoneGesture?.valid == true)
        if case let .drag(a, b, _) = horizEdge {
            XCTAssertEqual(a.y, 0.955, accuracy: 0.001)
            XCTAssertEqual(b.y, 0.955, accuracy: 0.001)
        } else { XCTFail("Expected horizontal edge drag") }

        // A hold discarded by a view reset must never turn into a tap on a later release.
        var split = SkydiveCursor(width: 720, height: 1280)
        _ = try split.decode(move(320), now: 1)
        _ = try split.decode(drag, now: 1.05)
        XCTAssertTrue(split.holding)
        split = split.idle
        XCTAssertFalse(split.holding)
        XCTAssertThrowsError(try split.decode(release, now: 2.0))
    }

    func testStableForegroundAndScrollGuard() {
        var gate = StableForeground()
        XCTAssertFalse(gate.sample(1, at: 1))
        XCTAssertFalse(gate.sample(1, at: 1.2))
        XCTAssertFalse(gate.sample(2, at: 1.3))
        XCTAssertFalse(gate.sample(2, at: 1.5))
        XCTAssertTrue(gate.sample(2, at: 1.6))
        XCTAssertFalse(gate.sample(2, at: 2))
        XCTAssertFalse(gate.sample(0, at: 2.2))
        let a: [String: Any] = ["type": "computer.scroll", "dy": 4]
        XCTAssertTrue(ScrollSequence.continues(a, a))
        XCTAssertFalse(ScrollSequence.continues(a, nil))
        XCTAssertFalse(ScrollSequence.continues(a, ["type": "computer.scroll", "dy": -2]))
        XCTAssertFalse(ScrollSequence.continues(a, ["type": "computer.click", "dy": 4]))
    }

    func testClickMoveAndBounds() throws {
        var cursor = SkydiveCursor(width: 720, height: 1280)
        let cmd = try cursor.decode(["type": "computer.click", "x": 360, "y": 640], now: 1.0)
        XCTAssertEqual(cmd, .action(.tap(CGPoint(x: 0.5, y: 0.5))))

        // Relative move from previous point
        let move = try cursor.decode(["type": "computer.move", "x": ["relative": 72], "y": ["relative": -128]], now: 1.1)
        XCTAssertEqual(move, .position)
        XCTAssertEqual(cursor.point?.x ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(cursor.point?.y ?? -1, 0.4, accuracy: 0.001)

        // Out-of-bounds rejected
        XCTAssertThrowsError(try cursor.decode(["type": "computer.click", "x": 720, "y": 10], now: 1.2))
        XCTAssertThrowsError(try cursor.decode(["type": "computer.click", "x": -1, "y": 10], now: 1.2))
    }

    func testOpenAppAndReservedTokenRejection() throws {
        var cursor = SkydiveCursor(width: 720, height: 1280)
        let open = try cursor.decode(["type": "computer.text", "text": "[[skydive:open:Calculator]]"], now: 1.0)
        XCTAssertEqual(open, .action(.open("Calculator")))

        let plain = try cursor.decode(["type": "computer.text", "text": "hello world"], now: 1.1)
        XCTAssertEqual(plain, .action(.type("hello world")))

        // Malformed control token must never fall through to typing
        XCTAssertThrowsError(try cursor.decode(["type": "computer.text", "text": "[[skydive:open:com.apple.mobilecal]]"], now: 1.2))
        XCTAssertThrowsError(try cursor.decode(["type": "computer.text", "text": "[[skydive:broken"], now: 1.2))
    }

    func testScrollAndNavigationHotkeys() throws {
        var cursor = SkydiveCursor(width: 720, height: 1280)
        let scroll = try cursor.decode(["type": "computer.scroll", "dy": -8], now: 1.0)
        if case .action(.drag(let from, let to, let dur)) = scroll {
            XCTAssertGreaterThan(from.y, to.y)
            XCTAssertEqual(dur, 0.16, accuracy: 0.001)
        } else {
            XCTFail("Expected drag for scroll")
        }

        XCTAssertEqual(try cursor.decode(["type": "computer.press", "key": "home"], now: 1.1), .action(.home))
        XCTAssertEqual(try cursor.decode(["type": "computer.hotkey", "name": "spotlight"], now: 1.2), .action(.spotlight))
        XCTAssertEqual(try cursor.decode(["type": "computer.hotkey", "name": "app_switcher"], now: 1.3), .action(.switcher))
        XCTAssertEqual(try cursor.decode(["type": "computer.press", "key": "Return"], now: 1.4), .action(.key("enter")))
        XCTAssertEqual(try cursor.decode(["type": "computer.press", "key": "Backspace"], now: 1.5), .action(.key("backspace")))
    }

    func testReplyConfirmCallLineAndTrouble() {
        let body: [String: Any] = ["ink": ["tool": "text1", "text": "[help] Which contact should I message?"]]
        let text = SkydiveReply.text(body)
        XCTAssertEqual(text, "Which contact should I message?")
        XCTAssertEqual(SkydiveReply.kind(body, text: text!), .question)

        var line = SkydiveCallLine()
        line.said(text!, question: true)
        XCTAssertFalse(line.mayHangUp())
        XCTAssertFalse(line.mayHangUp())
        XCTAssertTrue(line.mayHangUp())

        let ask = SkydiveConfirmRequest(["title": "Pay $12.99", "message": "Confirm order in Uber Eats"])
        XCTAssertEqual(ask.text, "Pay $12.99. Confirm order in Uber Eats")

        let usage = SkydiveTrouble(["error": ["code": "usage_limit_reached"]])
        XCTAssertEqual(usage.kind, .usage)
        XCTAssertTrue(usage.ends)
        XCTAssertFalse(usage.mayRejoin)

        let access = SkydiveTrouble([:], status: 403)
        XCTAssertEqual(access.kind, .access)
        XCTAssertFalse(access.mayRejoin)

        let backlog = SkydiveTrouble(["error": ["message": "Too many commands awaiting results"]])
        XCTAssertEqual(backlog.kind, .backlog)
        XCTAssertFalse(backlog.ends)
        XCTAssertTrue(backlog.mayRejoin)
    }

    func testFreshViewAndInstructions() {
        var view = SkydiveFreshView()
        XCTAssertFalse(view.admits(10.0))
        XCTAssertTrue(view.update(1, after: 5.0))
        view.presented(1, captured: 4.9, now: 5.1) // captured before switch
        XCTAssertFalse(view.shown)
        view.presented(1, captured: 5.2, now: 5.3)
        XCTAssertTrue(view.shown)
        XCTAssertFalse(view.admits(5.2))
        XCTAssertTrue(view.admits(5.3))

        let prompt = SkydiveInstructions(width: 720, height: 1280, earlier: "Done", aloud: true, languageMode: "ar")
        XCTAssertTrue(prompt.text.contains("[[skydive:open:App Name]]"))
        XCTAssertTrue(prompt.text.contains("Arabic"))
        XCTAssertTrue(prompt.text.contains("Done"))
    }

    func testControlRecoveryStateMachineAndFocusGrace() {
        var recovery = SkydiveControlRecovery()
        XCTAssertFalse(recovery.paused)
        // Before 2.4s expiry, only poll.
        XCTAssertEqual(recovery.step(at: 2.0, lastValid: 0.0), .poll)
        // Attempt 1 & 2 reopen AX without pausing input.
        XCTAssertEqual(recovery.step(at: 2.5, lastValid: 0.0), .reopenContext)
        XCTAssertFalse(recovery.paused)
        XCTAssertEqual(recovery.step(at: 3.0, lastValid: 0.0), .poll) // backoff active
        XCTAssertEqual(recovery.step(at: 4.6, lastValid: 0.0), .reopenContext)
        XCTAssertFalse(recovery.paused)
        // Attempt 3 pauses input and replaces driver.
        XCTAssertEqual(recovery.step(at: 8.7, lastValid: 0.0), .replaceDriver)
        XCTAssertTrue(recovery.paused)
        recovery.restored()
        XCTAssertFalse(recovery.paused)
        XCTAssertEqual(recovery.attempt, 0)

        // 200ms focus grace only applies to text immediately following a tap.
        XCTAssertEqual(SkydiveFocusGrace.delay(lastTapAt: 10.0, now: 10.05, isTextInput: true), 0.15, accuracy: 0.001)
        XCTAssertEqual(SkydiveFocusGrace.delay(lastTapAt: 10.0, now: 10.25, isTextInput: true), 0.0, accuracy: 0.001)
        XCTAssertEqual(SkydiveFocusGrace.delay(lastTapAt: 10.0, now: 10.05, isTextInput: false), 0.0, accuracy: 0.001)
    }
}
