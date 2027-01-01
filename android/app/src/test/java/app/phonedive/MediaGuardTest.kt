package app.phonedive

import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaGuardTest {
    private val video = listOf(AudioAttributes.USAGE_MEDIA)
    private val speaker = listOf(AudioDeviceInfo.TYPE_BUILTIN_EARPIECE, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)

    @Test fun `a video or a game on the loudspeaker is audible`() {
        assertTrue(MediaRules.audible(true, video, 5, speaker))
        assertTrue(MediaRules.audible(true, listOf(AudioAttributes.USAGE_GAME), 5, speaker))
        assertTrue("PhoneDive holds the volume at zero", MediaRules.audible(true, video, null, speaker))
    }

    @Test fun `the voice of PhoneDive is not another app`() =
        assertFalse(MediaRules.audible(true, listOf(AudioAttributes.USAGE_ASSISTANT), 5, speaker))

    @Test fun `headphones, volume zero and a paused video change nothing`() {
        assertFalse(MediaRules.audible(true, video, 5, speaker + AudioDeviceInfo.TYPE_BLUETOOTH_A2DP))
        assertFalse(MediaRules.audible(true, video, 5, speaker + AudioDeviceInfo.TYPE_WIRED_HEADPHONES))
        assertFalse(MediaRules.audible(true, video, 0, speaker))
        assertFalse(MediaRules.audible(false, video, 5, speaker))
    }

    @Test fun `the video continues when the turn is over`() {
        assertFalse(MediaRules.turnOver(micOpen = true, conversing = true, idleMs = 0, heldMs = 20_000))
        assertFalse(MediaRules.turnOver(micOpen = true, conversing = false, idleMs = 3_000, heldMs = 20_000))
        assertTrue(MediaRules.turnOver(micOpen = true, conversing = false, idleMs = 6_500, heldMs = 20_000))
        assertTrue(MediaRules.turnOver(micOpen = false, conversing = false, idleMs = 0, heldMs = 2_000))
        assertTrue(MediaRules.turnOver(micOpen = true, conversing = true, idleMs = 0, heldMs = 130_000))
    }
}
