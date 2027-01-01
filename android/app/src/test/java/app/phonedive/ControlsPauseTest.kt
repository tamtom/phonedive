package app.phonedive

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class ControlsPauseTest {
    @Test fun aNewUserSeesTheSetupAtOnce() {
        assertFalse(ControlsPause.comesBack(worked = false, switchOn = false, vivo = true, waitedMs = 0))
    }

    @Test fun vivoGivesThePermissionBackAfterTheSettingsApp() {
        assertTrue(ControlsPause.comesBack(worked = true, switchOn = false, vivo = true, waitedMs = 9_000))
        assertFalse(ControlsPause.comesBack(worked = true, switchOn = false, vivo = true, waitedMs = ControlsPause.WAIT_MS))
    }

    @Test fun onOtherPhonesOnlyAnOpenSwitchIsWorthTheWait() {
        assertTrue(ControlsPause.comesBack(worked = true, switchOn = true, vivo = false, waitedMs = 500))
        assertFalse(ControlsPause.comesBack(worked = true, switchOn = false, vivo = false, waitedMs = 0))
    }

    @Test fun aShortGapBetweenVideosDoesNotChangeTheMicrophone() {
        assertTrue(MediaRules.stillPlaying(loud = true, sinceLoudMs = 60_000))
        assertTrue(MediaRules.stillPlaying(loud = false, sinceLoudMs = 650))
        assertFalse(MediaRules.stillPlaying(loud = false, sinceLoudMs = MediaRules.GAP_MS))
    }

    @Test fun theVoiceOfSkydiveIsLoudAndItsSilenceIsNot() {
        fun sound(level: Short) = ByteBuffer.allocateDirect(960).order(ByteOrder.LITTLE_ENDIAN).apply { repeat(480) { putShort(level) }; flip() }
        val voice = sound(1_000)
        assertTrue(SkydiveQuiet.isLoud(voice, 150.0))
        assertTrue(voice.position() == 0 && voice.remaining() == 960)
        assertFalse(SkydiveQuiet.isLoud(sound(3), 150.0))
    }
}
