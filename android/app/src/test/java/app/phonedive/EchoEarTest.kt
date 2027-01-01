package app.phonedive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EchoEarTest {
    /** Each number is the level of 100 ms, given as pieces of 10 ms like WebRTC does. Returns how often speech started. */
    private fun EchoEar.hear(vararg levels: Int, learn: Boolean = true): Int =
        levels.sumOf { level -> (1..10).count { add(level.toDouble(), 10, learn) } }

    // Real levels from a vivo I2408 with a talk on YouTube.
    private val videoOnly = intArrayOf(0, 0, 8, 0, 177, 74, 4, 0, 0, 0, 0, 0, 39, 80, 0, 0, 76, 13, 0, 9, 0, 60, 86, 118, 148, 31, 30, 3, 2, 0)
    private val voice = intArrayOf(0, 236, 480, 179, 445, 313, 110, 291, 248, 494, 595, 714, 572)

    @Test fun `a phone that removes the video proves it in five seconds`() {
        val ear = EchoEar(clean = false)
        ear.hear(*IntArray(49)); assertFalse(ear.clean)
        ear.hear(0); assertTrue(ear.clean)
    }

    @Test fun `a phone that hears the video stays with the wake word`() {
        val ear = EchoEar(clean = false)
        val talk = IntArray(600) { if (it % 10 < 4) 30 else 900 }
        assertEquals(0, ear.hear(*talk))
        assertFalse(ear.clean)
    }

    @Test fun `a quiet video proves nothing`() {
        val ear = EchoEar(clean = false)
        ear.hear(*IntArray(500), learn = false)
        assertFalse(ear.clean)
    }

    @Test fun `the rest of a removed video is not a voice`() = assertEquals(0, EchoEar(clean = true).hear(*videoOnly))

    @Test fun `a voice is found within half a second`() {
        assertEquals(1, EchoEar(clean = true).hear(*voice.copyOf(5)))
    }

    @Test fun `a phone that hears the video after all goes back to the wake word`() {
        val ear = EchoEar(clean = true)
        assertFalse(ear.turnEnded(voiceAfterMuteMs = 0, playedMs = 400))
        assertFalse(ear.turnEnded(voiceAfterMuteMs = 0, playedMs = 400))
        assertTrue(ear.turnEnded(voiceAfterMuteMs = 100, playedMs = 400))
        ear.hear(*IntArray(500))
        assertFalse("no second chance now", ear.clean)
    }

    @Test fun `short words and real sentences are not a fault`() {
        val ear = EchoEar(clean = true)
        repeat(10) { assertFalse(ear.turnEnded(voiceAfterMuteMs = 0, playedMs = 20_000)) }
        repeat(10) { assertFalse(ear.turnEnded(voiceAfterMuteMs = 0, playedMs = 400)); assertFalse(ear.turnEnded(voiceAfterMuteMs = 900, playedMs = 400)) }
        assertTrue(ear.clean)
    }

    @Test fun `noise after the turn is measured in full blocks`() {
        val ear = EchoEar(clean = true)
        assertEquals(1, (1..10).count { ear.voice(400.0, 10) })
        assertEquals(0, (1..10).count { ear.voice(20.0, 10) })
    }

    @Test fun `only a loud enough video can prove the echo cancellation`() {
        assertTrue(MediaRules.loudEnough(6, 15)); assertFalse(MediaRules.loudEnough(5, 15)); assertFalse(MediaRules.loudEnough(0, 0))
    }
}
