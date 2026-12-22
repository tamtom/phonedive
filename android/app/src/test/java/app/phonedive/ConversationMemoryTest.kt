package app.phonedive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ConversationMemoryTest {
    private val now = 1_000_000_000L

    @Test
    fun keepsTheLastTwelveTurnsOldestFirst() {
        val m = ConversationMemory()
        for (i in 1..20) m.record(ConversationTurn("request $i", "App", "open \"App\"", "Done", now + i))
        val block = m.promptBlock(now + 30)
        assertEquals(12, m.size)
        assertFalse(block.contains("request 8\""))
        assertTrue(block.indexOf("request 9\"") in 0 until block.indexOf("request 20\""))
    }

    @Test
    fun longTurnsStayUnderTheSizeLimit() {
        val m = ConversationMemory()
        for (i in 1..12) m.record(ConversationTurn("$i " + "u".repeat(900), "App", "a".repeat(900), "s".repeat(900), now + i))
        val block = m.promptBlock(now + 30)
        assertTrue(block.length < ConversationMemory.MAX_CHARS + 200)
        assertTrue(block.contains("\"12 u"))
    }

    @Test
    fun oldTurnsAreNotUsed() {
        val m = ConversationMemory()
        m.record(ConversationTurn("request", "App", "open", null, now))
        assertEquals("", m.promptBlock(now + ConversationMemory.MAX_AGE_MS + 1))
    }

    @Test
    fun aConfirmAnswerStaysInItsLiveTurn() {
        val m = ConversationMemory()
        val r = LiveTurnRecorder()
        r.begin(nowMs = now)
        r.heard("install the coffee app")
        assertNull(r.turn(""))
        r.did("open \"App Store\"\ntap \"Search\"")
        m.record(r.turn("App Store")!!)
        r.begin(isConfirmAnswer = true, nowMs = now + 5)
        r.heard("yes")
        r.did("tap \"Get\"")
        val t = r.turn("App Store")!!
        m.record(t)
        assertEquals(1, m.size)
        assertEquals("install the coffee app", t.userText)
        assertEquals("open \"App Store\"; tap \"Search\"; tap \"Get\"", t.summary)
        r.begin(nowMs = now + 9)
        r.heard("open it")
        r.did("tap \"Open\"")
        m.record(r.turn("")!!)
        assertEquals(2, m.size)
    }

    @Test
    fun splitsCommandsOutsideQuotes() {
        assertEquals(listOf("back", "tap 951 525", "type \"a | b; c\""), Grammar.splitCommands("back | tap 951 525\ntype \"a | b; c\""))
    }
}
