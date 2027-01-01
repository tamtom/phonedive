package app.phonedive

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EchoMicCheckTest {
    private fun EchoMicCheck.silence(ms: Int) = repeat(ms / 80) { frame(silent = true) }

    @Test fun aMicrophoneThatNeverGivesSoundIsDead() {
        val check = EchoMicCheck(80)
        check.silence(5_900); assertFalse(check.dead)
        check.silence(400); assertTrue(check.dead)
    }

    @Test fun silenceAfterTheFirstSoundIsNotAFault() {
        val check = EchoMicCheck(80)
        check.frame(silent = false)
        check.silence(600_000)
        assertFalse(check.dead)
        check.opened(); check.silence(60_000)
        assertFalse(check.dead)
    }

    @Test fun aMicrophoneThatWorkedBeforeIsNeverDead() {
        var stored = 0
        EchoMicCheck(80) { stored++ }.apply { frame(silent = false); frame(silent = false) }
        assertTrue(stored == 1)
        val later = EchoMicCheck(80, heard = true)
        later.silence(600_000)
        assertFalse(later.dead)
    }

    @Test fun eachNewStartGetsTheFullTime() {
        val check = EchoMicCheck(80)
        check.silence(4_000); check.opened(); check.silence(4_000)
        assertFalse(check.dead)
    }

    @Test fun aMicrophoneThatDoesNotOpenIsDead() {
        val check = EchoMicCheck(80)
        check.failed()
        assertTrue(check.dead)
    }
}
