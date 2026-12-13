package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PictureScrollTest {
    @Test fun fingerAndParallelPanScrollThePicture() {
        val one = PictureStroke()
        one.down(1, 10.0, 20.0)
        one.move(1, 16.0, 24.0)
        assertEquals(PictureStroke.Owner.OPEN, one.classify(8.0))
        one.move(1, 50.0, 20.0)
        assertEquals(PictureStroke.Owner.SCROLL, one.classify(8.0))
        val across = one.takeDelta()
        val step = PictureScroll.step(across.first, across.second, 200.0, 100.0)
        assertNotNull(step)
        assertEquals(0.2, step.first, 1e-9)
        assertEquals(0.0, step.second, 1e-9)
        val scroll = PictureScroll.scroll(0.25, 0.4, step.first, step.second)
        assertNotNull(scroll)
        @Suppress("UNCHECKED_CAST") val body = scroll["scroll"] as Map<String, Any?>
        assertEquals(0.25, body["x"])
        assertEquals(0.2, body["dx"])
        assertEquals(0.0, body["dy"])
        assertTrue(PictureScroll.allowed(scroll))
        assertTrue(PictureScroll.allowed(PictureScroll.phase(ScrollPhase.BEGAN, 0.25, 0.4)!!))

        val pair = PictureStroke()
        pair.down(1, 0.0, 0.0)
        pair.down(2, 80.0, 0.0)
        pair.move(1, 0.0, 30.0)
        pair.move(2, 80.0, 30.0)
        assertEquals(PictureStroke.Owner.SCROLL, pair.classify(8.0))
        val down = pair.takeDelta()
        val vertical = PictureScroll.step(down.first, down.second, 200.0, 100.0)
        assertNotNull(vertical)
        assertEquals(0.0, vertical.first, 1e-9)
        assertEquals(0.3, vertical.second, 1e-9)
        pair.move(1, 0.0, 50.0)
        pair.move(2, 90.0, 50.0)
        assertEquals(PictureStroke.Owner.SCROLL, pair.classify(8.0))

        val host = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true,"scopedScroll":1}"""
                .toByteArray(),
        )
        assertNotNull(host)
        assertEquals(1, host.scopedScroll)
        assertTrue(PictureScroll.offered(host))
        val hello = Payloads.hello("0.0.1", "1", "Galaxy", scopedScroll = true)
        assertEquals(1, hello["scopedScroll"])
        assertNull(
            WindowList.parse(
                """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true}""".toByteArray(),
            )!!.scopedScroll,
        )
    }

    @Test fun pinchAndStaleGrantDoNotScroll() {
        val pinch = PictureStroke()
        pinch.down(1, 0.0, 50.0)
        pinch.down(2, 40.0, 50.0)
        pinch.move(1, -30.0, 50.0)
        pinch.move(2, 70.0, 50.0)
        assertEquals(PictureStroke.Owner.PINCH, pinch.classify(8.0, panTogether = true))
        pinch.move(1, -30.0, 90.0)
        pinch.move(2, 70.0, 90.0)
        assertEquals(PictureStroke.Owner.PINCH, pinch.classify(8.0))

        assertFalse(ScopedPointer.exactWindow(Input.scroll(0.2, 0.2, 0.4, 0.2)))
        assertFalse(ScopedPointer.exactWindow(Input.scrollGesture(ScrollPhase.BEGAN, 0.2, 0.2)))
        assertFalse(PictureScroll.allowed(Input.scroll(0.2, 0.2, 1.2, 0.0)))
        assertFalse(PictureScroll.allowed(Input.scroll(1.0, 0.2, 0.1, 0.0)))
        assertNull(PictureScroll.step(Double.NaN, 1.0, 10.0, 10.0))
        assertNull(PictureScroll.step(0.0, 0.0, 10.0, 10.0))

        val plain = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true}""".toByteArray(),
        )
        val locked = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true,"scopedScroll":1,"locked":true}"""
                .toByteArray(),
        )
        val whole = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"desktop":{}},"scopedScroll":1}""".toByteArray(),
        )
        assertFalse(PictureScroll.offered(plain))
        assertFalse(PictureScroll.offered(locked))
        assertFalse(PictureScroll.offered(whole))
        assertFalse(Payloads.hello("0.0.1", "1", "Galaxy").containsKey("scopedScroll"))

        val tokenA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        val tokenB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        val first = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true,"scopedScroll":1,"inlineField":{"token":"$tokenA","revision":1}}"""
                .toByteArray(),
        )
        val next = WindowList.parse(
            """{"macName":"Mac","windows":[],"active":{"window":{"_0":7}},"scopedWindow":true,"scopedScroll":1,"inlineField":{"token":"$tokenB","revision":1}}"""
                .toByteArray(),
        )
        assertNotNull(first)
        assertNotNull(next)
        assertTrue(PictureScroll.stale(PictureScroll.grant(first), next))
        assertFalse(PictureScroll.stale(PictureScroll.grant(first), first))
        assertFalse(PictureScroll.cancelsTouch(PictureScroll.grant(first), next, pendingTap = true))
        assertTrue(PictureScroll.cancelsTouch(PictureScroll.grant(first), next, pendingTap = false))
        assertTrue(PictureScroll.cancelsTouch(PictureScroll.grant(first), next.copy(locked = true), pendingTap = true))
        assertTrue(PictureScroll.cancelsTouch(PictureScroll.grant(first), next.copy(active = Source.Window(8)), pendingTap = true))
    }
}
