package app.phonedive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class JellyCursorTest {
    private fun body() = JellyBody(40f).apply { place(100f, 100f); moveTo(900f, 1500f) }
    private fun JellyBody.run(ms: Int, each: () -> Unit = {}) = repeat(ms / 8) { step(0.008f); each() }

    @Test fun `the drop is on the button when the finger touches`() {
        val b = body()
        b.run(160)
        assertTrue("still ${b.distance} px away", b.distance < 40f)
    }

    @Test fun `it pulls a tail while it moves, then the tail comes back`() {
        val b = body()
        var longest = 0f
        b.run(900) { longest = maxOf(longest, b.tailLength) }
        assertTrue("tail $longest", longest in 140f..260f)
        assertTrue(b.tailLength < 4f)
        assertEquals(900f, b.x, 0.6f)
        assertEquals(1500f, b.y, 0.6f)
    }

    @Test fun `it wobbles on arrival and then rests`() {
        val b = body()
        var most = 0f; var least = 0f
        b.run(1600) { most = maxOf(most, b.stretch); least = minOf(least, b.stretch) }
        assertTrue("long $most, flat $least", most > 0.12f && least < -0.03f)
        assertFalse(b.moving)
    }

    @Test fun `a tap squashes the drop`() {
        val b = JellyBody(40f).apply { place(0f, 0f); tap() }
        var least = 1f
        b.run(200) { least = minOf(least, b.press) }
        assertTrue("$least", least < 0.85f)
    }

    @Test fun `a late frame does not throw the drop away`() {
        val b = body()
        repeat(40) { b.step(3f) }
        assertEquals(900f, b.x, 1f)
    }
}
