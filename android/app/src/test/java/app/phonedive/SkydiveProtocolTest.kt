package app.phonedive

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SkydiveProtocolTest {

    @Test
    fun clickMoveAndBounds() {
        val cursor = SkydiveCursor(720, 1280)
        val cmd = cursor.decode(JSONObject("""{"type":"computer.click","x":360,"y":640}"""), 1.0)
        val tap = (cmd as SkydiveCommand.Action).action as SkydiveAction.Tap
        assertEquals(0.5, tap.point.x, 0.001)
        assertEquals(0.5, tap.point.y, 0.001)

        val move = cursor.decode(
            JSONObject("""{"type":"computer.move","x":{"relative":72},"y":{"relative":-128}}"""),
            1.1,
        )
        assertEquals(SkydiveCommand.Position, move)
        assertEquals(0.6, cursor.point!!.x, 0.001)
        assertEquals(0.4, cursor.point!!.y, 0.001)

        var threw = false
        try {
            cursor.decode(JSONObject("""{"type":"computer.click","x":720,"y":10}"""), 1.2)
        } catch (e: SkydiveCursorException) {
            threw = e.kind == SkydiveCursorException.Kind.BOUNDS
        }
        assertTrue(threw)
    }

    @Test
    fun openAppAndReservedTokens() {
        val cursor = SkydiveCursor(720, 1280)
        val open = cursor.decode(JSONObject("""{"type":"computer.text","text":"[[skydive:open:Calculator]]"}"""), 1.0)
        assertEquals(SkydiveCommand.Action(SkydiveAction.Open("Calculator")), open)

        val plain = cursor.decode(JSONObject("""{"type":"computer.text","text":"hello world"}"""), 1.1)
        assertEquals(SkydiveCommand.Action(SkydiveAction.Type("hello world")), plain)

        var rejectedBundle = false
        try {
            cursor.decode(JSONObject("""{"type":"computer.text","text":"[[skydive:open:com.android.settings]]"}"""), 1.2)
        } catch (_: SkydiveCursorException) {
            rejectedBundle = true
        }
        assertTrue(rejectedBundle)

        assertTrue(SkydiveLaunchName.reserved("[[skydive:broken"))
    }

    @Test
    fun scrollAndHotkeys() {
        val cursor = SkydiveCursor(720, 1280)
        val scroll = cursor.decode(JSONObject("""{"type":"computer.scroll","dy":-8}"""), 1.0)
        val drag = (scroll as SkydiveCommand.Action).action as SkydiveAction.Drag
        assertTrue(drag.from.y > drag.to.y)
        assertEquals(0.16, drag.durationSec, 0.001)

        assertEquals(SkydiveCommand.Action(SkydiveAction.Home), cursor.decode(JSONObject("""{"type":"computer.press","key":"home"}"""), 1.1))
        assertEquals(SkydiveCommand.Action(SkydiveAction.Switcher), cursor.decode(JSONObject("""{"type":"computer.hotkey","name":"app_switcher"}"""), 1.2))
        assertEquals(SkydiveCommand.Action(SkydiveAction.Key("enter")), cursor.decode(JSONObject("""{"type":"computer.press","key":"Return"}"""), 1.3))
        assertEquals(SkydiveCommand.Action(SkydiveAction.Key("backspace")), cursor.decode(JSONObject("""{"type":"computer.press","key":"Backspace"}"""), 1.4))
    }

    @Test
    fun replyConfirmCallLineAndTrouble() {
        val body = JSONObject("""{"ink":{"tool":"text1","text":"[help] Which contact should I message?"}}""")
        val text = SkydiveReply.text(body)!!
        assertEquals("Which contact should I message?", text)
        assertEquals(SkydiveReply.Kind.QUESTION, SkydiveReply.kind(body, text))

        val line = SkydiveCallLine()
        line.said(question = true)
        assertFalse(line.mayHangUp())
        assertFalse(line.mayHangUp())
        assertTrue(line.mayHangUp())

        val ask = SkydiveConfirmRequest.parse(JSONObject("""{"title":"Pay $12.99","message":"Confirm order"}"""))
        assertEquals("Pay $12.99. Confirm order", ask.text)

        val usage = SkydiveTrouble.parse(JSONObject("""{"error":{"code":"usage_limit_reached"}}"""))
        assertEquals(SkydiveTrouble.Kind.USAGE, usage.kind)
        assertTrue(usage.ends)
        assertFalse(usage.mayRejoin)

        val access = SkydiveTrouble.parse(JSONObject(), status = 403)
        assertEquals(SkydiveTrouble.Kind.ACCESS, access.kind)
        assertFalse(access.mayRejoin)

        val backlog = SkydiveTrouble.parse(JSONObject("""{"error":{"message":"awaiting results"}}"""))
        assertEquals(SkydiveTrouble.Kind.BACKLOG, backlog.kind)
        assertFalse(backlog.ends)
        assertTrue(backlog.mayRejoin)
    }

    @Test
    fun freshViewAndInstructions() {
        val view = SkydiveFreshView()
        assertFalse(view.admits(10.0))
        assertTrue(view.update(1L, after = 5.0))
        view.presented(1L, captured = 4.9, now = 5.1)
        assertFalse(view.shown)
        view.presented(1L, captured = 5.2, now = 5.3)
        assertTrue(view.shown)
        assertFalse(view.admits(5.2))
        assertTrue(view.admits(5.3))

        val prompt = SkydiveInstructions.build(720, 1280, earlier = "Done", aloud = true, languageMode = "ar")
        assertTrue(prompt.contains("[[skydive:open:App Name]]"))
        assertTrue(prompt.contains("Arabic"))
        assertTrue(prompt.contains("Done"))
    }
}
