package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScopedPointerTest {
    @Test fun edgeAndMargin() {
        val nudged = ScopedPointer.inside(1.0, 1.0)
        assertNotNull(nudged)
        assertTrue(nudged.first < 1.0 && nudged.second < 1.0)
        assertNull(ScopedPointer.inside(-0.01, 0.2))
        assertNull(ScopedPointer.framePoint(0.0, 0.0, 10.0, 10.0, 80.0, 40.0))
        val onEdge = ScopedPointer.framePoint(90.0, 50.0, 10.0, 10.0, 80.0, 40.0)
        assertNotNull(onEdge)
        assertTrue(onEdge.first < 1.0)
    }

    @Test fun letterboxAndZoom() {
        val room = ScopedPointer.Box(0.0, 0.0, 100.0, 100.0)
        val fitted = ScopedPointer.videoBox(room, 200.0, 100.0, 1.0, 0.0, 0.0)
        assertEquals(0.0, fitted.left)
        assertEquals(25.0, fitted.top)
        assertNull(ScopedPointer.framePoint(0.0, 0.0, fitted.left, fitted.top, fitted.width, fitted.height))
        val zoomed = ScopedPointer.videoBox(room, 200.0, 100.0, 2.0, 0.0, 0.0)
        val point = ScopedPointer.framePoint(0.0, 10.0, zoomed.left, zoomed.top, zoomed.width, zoomed.height)
        assertNotNull(point)
        assertEquals(0.25, point.first, 1e-9)
        assertEquals(0.1, point.second, 1e-9)
    }

    @Test fun onlyExactWindowEvents() {
        assertEquals(0.5, ScopedPointer.page(0.0, 4.0))
        assertEquals(-0.5, ScopedPointer.page(0.2, -1.0))
        assertNull(ScopedPointer.page(2.0, 0.4))
        assertTrue(ScopedPointer.exactWindow(Input.pointer(PointerAction.LEFT_UP, 0.0, 0.2)))
        assertTrue(ScopedPointer.exactWindow(Input.scroll(0.2, 0.2, 0.0, 0.5)))
        assertTrue(ScopedPointer.exactWindow(Input.text("a")))
        assertFalse(ScopedPointer.exactWindow(Input.pointer(PointerAction.MOVE, 0.2, 0.2)))
        assertFalse(ScopedPointer.exactWindow(Input.pointer(PointerAction.LEFT_DOWN, 0.2, 0.2)))
        assertFalse(ScopedPointer.exactWindow(Input.pointer(PointerAction.LEFT_UP, 1.0, 0.2)))
        assertFalse(ScopedPointer.exactWindow(Input.scroll(0.2, 0.2, 0.4, 0.2)))
        assertFalse(ScopedPointer.exactWindow(Input.scrollGesture(ScrollPhase.BEGAN, 0.2, 0.2)))
        val scroll = ScopedPointer.verticalScroll(1.0, 0.25, 2.0)
        assertNotNull(scroll)
        @Suppress("UNCHECKED_CAST") val body = scroll["scroll"] as Map<String, Any?>
        assertEquals(0.0, body["dx"])
        assertEquals(1.0, body["dy"])
        assertTrue((body["x"] as Double) < 1.0)
    }
}
