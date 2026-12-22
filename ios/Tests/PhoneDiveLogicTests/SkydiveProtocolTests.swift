import CoreGraphics
import Foundation
import XCTest
@testable import PhoneDiveLogic

final class SkydiveProtocolTests: XCTestCase {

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
