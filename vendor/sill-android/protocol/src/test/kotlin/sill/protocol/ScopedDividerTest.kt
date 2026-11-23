package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Kind 205 on the live Claude seam, through the same zoomed picture as a tap. */
class ScopedDividerTest {
    private val token = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val tokenB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val strokeA = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    private val strokeB = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

    @Test fun horizontalDragUsesTheZoomedSeam() {
        val hello = Payloads.hello("0.0.1", "1", "Galaxy", scopedScroll = true, scopedDivider = true)
        assertEquals(1, hello["scopedDivider"])
        assertEquals(1, hello["scopedScroll"])
        val list = claude()
        val seam = list.scopedDivider
        assertNotNull(seam)
        assertEquals(token, seam.token)
        assertEquals(token, ScopedDivider.grant(list)?.token)
        val box = ScopedPointer.videoBox(
            ScopedPointer.Box(0.0, 0.0, 400.0, 300.0),
            frameW = 200.0, frameH = 100.0, zoom = 2.0, panX = 10.0, panY = -5.0,
        )
        assertEquals(800.0, box.width, 1e-9)
        val ids = ArrayDeque(listOf(strokeA, strokeB))
        val drag = ScopedDividerDrag { ids.removeFirst() }

        val inside = ScopedDividerDrag { ids.removeFirst() }
        inside.down(214.0, 145.0, box, list, 48.0)
        assertEquals(DividerMotion.Waiting, inside.move(216.0, 146.0, box))
        assertFalse(inside.suppressClick)
        assertNull(inside.up(216.0, 146.0, box))

        drag.down(202.0, 100.0, box, list, 48.0)
        assertEquals(DividerMotion.Waiting, drag.move(206.0, 101.0, box))
        val began = drag.move(282.0, 100.0, box)
        val begin = assertIs<DividerMotion.Send>(began).body
        assertEquals("begin", begin["phase"])
        assertEquals(token, begin["token"])
        assertEquals(strokeA, begin["stroke"])
        assertEquals(0.5, begin["x"] as Double, 1e-9)
        assertEquals(0.3875, begin["y"] as Double, 1e-9)
        assertEquals(0.1, begin["delta"] as Double, 1e-9)
        assertTrue(drag.suppressClick)
        assertTrue(seam.contains(begin["x"] as Double, begin["y"] as Double))
        val moved = assertIs<DividerMotion.Send>(drag.move(362.0, 110.0, box)).body
        assertEquals("move", moved["phase"])
        assertEquals(strokeA, moved["stroke"])
        assertEquals(0.2, moved["delta"] as Double, 1e-9)
        assertEquals(0.5, moved["x"] as Double, 1e-9)
        val ended = assertNotNull(drag.up(402.0, 130.0, box))
        assertEquals("end", ended["phase"])
        assertEquals(strokeA, ended["stroke"])
        assertEquals(0.25, ended["delta"] as Double, 1e-9)
        assertFalse(drag.suppressClick)

        val bytes = Wire.encode(Kind.SCOPED_DIVIDER_DRAG, Json.bytes(begin))
        val message = MessageReader(bytes.inputStream()).next()
        assertNotNull(message)
        assertEquals(Kind.SCOPED_DIVIDER_DRAG, message.kind)
        assertEquals(205, message.kind)
        val again = assertNotNull(ScopedDivider.parseDrag(Json.parseObject(message.payload)!!))
        assertEquals("begin", again["phase"])
        assertEquals(0.1, again["delta"] as Double, 1e-9)

        val owned = ScopedDividerDrag { strokeB }
        owned.down(214.0, 145.0, box, list, 12.0)
        val direct = assertIs<DividerMotion.Send>(owned.move(254.0, 145.0, box)).body
        assertEquals(0.505, direct["x"] as Double, 1e-9)
        assertEquals(0.5, direct["y"] as Double, 1e-9)
        assertEquals(0.05, direct["delta"] as Double, 1e-9)
        val clamped = assertIs<DividerMotion.Send>(owned.move(214.0 + 5000.0, 145.0, box)).body
        assertEquals(1.0, clamped["delta"] as Double, 1e-9)
        val back = assertIs<DividerMotion.Send>(owned.move(214.0 - 5000.0, 145.0, box)).body
        assertEquals(-1.0, back["delta"] as Double, 1e-9)
    }

    @Test fun badGrantsAndAbortsDoNotCrossTheWindow() {
        assertFalse(Payloads.hello("0.0.1", "1", "Galaxy").containsKey("scopedDivider"))
        assertFalse(Payloads.hello("0.0.1", "1", "Galaxy", scopedScroll = true).containsKey("scopedDivider"))
        assertNull(claude(locked = true).scopedDivider)
        assertNull(claude(scoped = false).scopedDivider)
        assertNull(claude(scoped = null).scopedDivider)
        assertNull(claude(bundle = "com.apple.Safari").scopedDivider)
        assertNull(claude(includeWindow = false).scopedDivider)
        assertNull(claude(divider = """{"token":"${token.uppercase()}","x":0.5,"y":0.2,"width":0.01,"height":0.6}""").scopedDivider)
        assertNull(claude(divider = """{"token":"$token","x":0.9,"y":0.2,"width":0.2,"height":0.6}""").scopedDivider)
        assertNull(claude(divider = """{"token":"$token","x":0.5,"y":0.2,"width":0.5,"height":0.6}""").scopedDivider)
        assertNull(claude(divider = """{"token":"$token","x":0.5,"y":0.2,"width":0.01,"height":0.1}""").scopedDivider)
        assertNull(claude(divider = """{"token":"not-a-uuid","x":0.5,"y":0.2,"width":0.01,"height":0.6}""").scopedDivider)
        assertEquals("Mac", claude(divider = """{"token":"$token","x":0.5}""").macName)
        assertNull(ScopedDivider.rect(mapOf(
            "token" to token, "x" to Double.NaN, "y" to 0.2, "width" to 0.01, "height" to 0.6,
        )))
        assertNull(ScopedDivider.rect(mapOf(
            "token" to token, "x" to 0.5, "y" to 0.2, "width" to Double.POSITIVE_INFINITY, "height" to 0.6,
        )))
        val desktop = assertNotNull(WindowList.parse(
            """{"macName":"Mac","windows":[{"id":7,"title":"Claude","appName":"Claude","bundleID":"${ScopedDivider.CLAUDE_BUNDLE}","width":800,"height":600}],"active":{"desktop":{}},"scopedWindow":true,"scopedDivider":{"token":"$token","x":0.5,"y":0.2,"width":0.01,"height":0.6}}""".toByteArray(),
        ))
        assertNull(desktop.scopedDivider)
        val other = WindowList.parse(
            """{"macName":"Mac","windows":[{"id":7,"title":"Claude","appName":"Claude","bundleID":"${ScopedDivider.CLAUDE_BUNDLE}","width":800,"height":600}],"active":{"window":{"_0":9}},"scopedWindow":true,"scopedDivider":{"token":"$token","x":0.5,"y":0.2,"width":0.01,"height":0.6}}""".toByteArray(),
        )
        assertNull(other?.scopedDivider)
        assertNull(ScopedDivider.drag(token, strokeA, "begin", 0.5, 0.5, 0.0))
        assertNull(ScopedDivider.drag(token, strokeA, "tap", 0.5, 0.5, 0.1))
        assertNull(ScopedDivider.parseDrag(mapOf("phase" to "begin", "delta" to 0.1)))
        assertFalse(ScopedDivider.isDrag(Input.scroll(0.2, 0.2, 0.0, 0.4)))

        val box = ScopedPointer.Box(-190.0, -55.0, 610.0, 345.0)
        val list = claude()
        val vertical = ScopedDividerDrag { strokeA }
        vertical.down(214.0, 145.0, box, list, 12.0)
        assertIs<DividerMotion.Open>(vertical.move(218.0, 185.0, box))
        assertFalse(vertical.suppressClick)
        assertIs<DividerMotion.Open>(vertical.move(280.0, 185.0, box))
        assertNull(vertical.up(280.0, 185.0, box))

        val missed = ScopedDividerDrag { strokeA }
        missed.down(190.0, 100.0, box, list, 12.0)
        assertIs<DividerMotion.Open>(missed.move(260.0, 100.0, box))

        val pinch = ScopedDividerDrag { strokeA }
        pinch.down(214.0, 145.0, box, list, 12.0)
        assertNull(pinch.extraFinger())
        assertIs<DividerMotion.Open>(pinch.move(280.0, 145.0, box))

        val drag = ScopedDividerDrag { strokeA }
        drag.down(214.0, 145.0, box, list, 12.0)
        assertIs<DividerMotion.Send>(drag.move(280.0, 145.0, box))
        val cancel = assertNotNull(drag.extraFinger())
        assertEquals("cancel", cancel["phase"])
        assertEquals(strokeA, cancel["stroke"])
        assertEquals(token, cancel["token"])
        assertFalse(drag.suppressClick)

        val refit = ScopedDividerDrag { strokeB }
        refit.down(214.0, 145.0, box, list, 12.0)
        assertIs<DividerMotion.Send>(refit.move(280.0, 145.0, box))
        val shifted = ScopedPointer.Box(box.left + 20.0, box.top, box.right + 20.0, box.bottom)
        val aborted = assertIs<DividerMotion.Send>(refit.move(300.0, 145.0, shifted)).body
        assertEquals("cancel", aborted["phase"])
        assertEquals(strokeB, aborted["stroke"])
        assertEquals(0.505, aborted["x"] as Double, 1e-9)
        assertEquals(0.5, aborted["y"] as Double, 1e-9)

        val queued = ScopedDivider.grant(list)
        assertNotNull(queued)
        drag.down(214.0, 145.0, box, list, 12.0)
        assertIs<DividerMotion.Send>(drag.move(280.0, 145.0, box))
        drag.drop()
        assertFalse(drag.suppressClick)
        assertNull(drag.cancel())
        assertIs<DividerMotion.Open>(drag.move(320.0, 145.0, box))
        assertTrue(ScopedDivider.stale(queued, claude(token = tokenB)))
        assertTrue(ScopedDivider.stale(queued, claude(launch = "L2")))
        assertTrue(ScopedDivider.stale(queued, claude(active = 8)))
        assertTrue(ScopedDivider.stale(queued, claude(locked = true)))
        assertFalse(ScopedDivider.stale(queued, list))
        assertEquals(12.0, ScopedDivider.boundedSlop(48.0, 800.0), 0.0)
        assertEquals(0.0, ScopedDivider.boundedSlop(12.0, 0.0), 0.0)
    }

    private fun claude(
        token: String = this.token,
        bundle: String = ScopedDivider.CLAUDE_BUNDLE,
        active: Long = 7,
        includeWindow: Boolean = true,
        locked: Boolean? = null,
        scoped: Boolean? = true,
        launch: String = "L1",
        divider: String? = """{"token":"$token","x":0.5,"y":0.2,"width":0.01,"height":0.6}""",
    ): WindowList {
        val windows = if (includeWindow) {
            """[{"id":$active,"title":"Claude","appName":"Claude","bundleID":"$bundle","width":800,"height":600}]"""
        } else "[]"
        val extra = buildString {
            append(""","launchID":"$launch"""")
            if (scoped != null) append(""","scopedWindow":$scoped""")
            if (locked != null) append(""","locked":$locked""")
            if (divider != null) append(""","scopedDivider":$divider""")
        }
        return WindowList.parse(
            """{"macName":"Mac","windows":$windows,"active":{"window":{"_0":$active}}$extra}""".toByteArray(),
        )!!
    }
}
