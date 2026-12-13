package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Kind 28 on the stream: three- and four-finger swipes, pinch, and spread. Two fingers do not arm. */
class MacGestureTest {
    private fun stroke() = MacGesture(24f, 40f, 20f)

    @Test
    fun threeFingersSwipeLeftAndFourFingersSwipeUp() {
        val left = stroke()
        left.down(1, 80f, 40f, 0)
        left.down(2, 120f, 40f, 10)
        left.down(3, 100f, 70f, 20)
        left.move(1, 20f, 42f, 80)
        left.move(2, 60f, 42f, 80)
        left.move(3, 40f, 72f, 80)
        assertEquals(MacGesture.Decision("swipeLeft", 3), left.up(1, 20f, 42f, 100))

        val up = stroke()
        up.down(1, 40f, 80f, 0)
        up.down(2, 80f, 80f, 10)
        up.down(3, 60f, 110f, 20)
        up.down(4, 100f, 100f, 30)
        up.move(1, 42f, 20f, 90)
        up.move(2, 82f, 20f, 90)
        up.move(3, 62f, 50f, 90)
        up.move(4, 102f, 40f, 90)
        assertEquals(MacGesture.Decision("swipeUp", 4), up.up(2, 82f, 20f, 110))
    }

    @Test
    fun pinchAndSpreadUseTheFingersThatMoved() {
        val pinch = stroke()
        pinch.down(1, 0f, 40f, 0)
        pinch.down(2, 120f, 40f, 10)
        pinch.down(3, 60f, 120f, 20)
        pinch.move(1, 40f, 60f, 80)
        pinch.move(2, 80f, 60f, 80)
        pinch.move(3, 60f, 80f, 80)
        assertEquals(MacGesture.Decision("pinch", 3), pinch.up(1, 40f, 60f, 100))

        val spread = stroke()
        spread.down(1, 40f, 60f, 0)
        spread.down(2, 80f, 60f, 10)
        spread.down(3, 60f, 80f, 20)
        spread.move(1, 0f, 20f, 80)
        spread.move(2, 140f, 20f, 80)
        spread.move(3, 60f, 150f, 80)
        assertEquals(MacGesture.Decision("spread", 3), spread.up(3, 60f, 150f, 100))
    }

    @Test
    fun twoFingersDoNotArmAndAnOlderHostIsIgnored() {
        val two = stroke()
        two.down(1, 0f, 0f, 0)
        two.down(2, 40f, 0f, 10)
        two.move(1, -40f, 0f, 80)
        two.move(2, 0f, 0f, 80)
        assertNull(two.up(1, -40f, 0f, 100))
        assertNull(two.up(2, 0f, 0f, 100))
        assertFalse(two.active())
        assertFalse(MacGesture.accepts(null))
        assertFalse(MacGesture.accepts(0))
        assertTrue(MacGesture.accepts(1))
    }
}
