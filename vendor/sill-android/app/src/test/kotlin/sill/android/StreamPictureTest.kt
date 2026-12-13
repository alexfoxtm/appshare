package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.FoldPosture
import sill.protocol.HingeBand
import sill.protocol.PictureStroke
import sill.protocol.PixelRect

class StreamPictureTest {
    @Test
    fun chromeStaysOnOneVisiblePageEvenWhenTheKeyboardCoversTheOther() {
        val book = FoldPosture.layout(900, 640, HingeBand(400, 0, 420, 640, vertical = true, halfOpen = true))
        val room = PixelRect(20, 60, 875, 350)
        assertEquals(listOf(PixelRect(420, 60, 875, 350), PixelRect(20, 60, 400, 350)), book.clearPanes(room))
        assertEquals(PixelRect(420, 60, 875, 350), book.largestPane(room))
        val tabletop = FoldPosture.layout(900, 640, HingeBand(0, 380, 900, 400, vertical = false, halfOpen = true))
        assertEquals(listOf(room), tabletop.clearPanes(room))
        assertEquals(room, tabletop.largestPane(room))
    }

    @Test
    fun parallelFingersRevealClippedEdgesAndKeepTapsMappedToTheWindow() {
        val slot = PixelRect(120, 100, 660, 410)
        val frame = PixelRect(40, 65, 840, 820)
        val automatic = StreamPicture.place(frame, slot, true, null, 24)
        assertTrue(automatic.canPan(slot))
        assertFalse(StreamPicture.place(slot, slot, false, null, 0).canPan(slot))

        val stroke = PictureStroke()
        stroke.down(27, 155.0, 124.0)
        stroke.down(6, 244.0, 162.0)
        stroke.move(27, 295.0, 315.0)
        stroke.move(6, 384.0, 353.0)
        assertEquals(PictureStroke.Owner.PAN, stroke.classify(8.0, panTogether = true))
        val (dx, dy) = stroke.takeDelta()
        val moved = automatic.pan(slot, dx.toFloat(), dy.toFloat())
        assertEquals(PixelRect(120, -154, 920, 601), moved.frame)
        assertEquals(slot, moved.visible)
        assertEquals(0.0, moved.point(120f, 100f, false)!!.first, 0.001)

        assertTrue(stroke.down(13, 442.0, 276.0))
        stroke.pan()
        assertEquals(0.0 to 0.0, stroke.takeDelta())
        stroke.move(27, 270.0, 275.0)
        stroke.move(6, 359.0, 313.0)
        stroke.move(13, 417.0, 236.0)
        val threeFingers = stroke.takeDelta()
        assertEquals(-25.0, threeFingers.first, 0.001)
        assertEquals(-40.0, threeFingers.second, 0.001)
        stroke.up(13)
        assertEquals(0.0 to 0.0, stroke.takeDelta())
        assertEquals(100, moved.pan(slot, 0f, 500f).frame.top)
        val farEdge = moved.pan(slot, -600f, -600f)
        assertEquals(slot.right, farEdge.frame.right)
        assertEquals(slot.bottom, farEdge.frame.bottom)

        val unzoomed = StreamPicture.place(PixelRect(slot.left, 100, slot.right, 600), slot, true, null, 24)
        assertTrue(unzoomed.canPan(slot))
        val aboveKeyboard = unzoomed.pan(slot, 200f, 200f)
        assertEquals(slot.left, aboveKeyboard.frame.left)
        assertEquals(slot.top, aboveKeyboard.frame.top)
    }

    @Test
    fun keyboardRevealsTheTappedFieldAtTheSameScaleAndRestoresTheOriginalPan() {
        val scaled = PixelRect(-75, 80, 1125, 880)
        val normalSlot = PixelRect(0, 84, 1040, 850)
        val aboveIme = PixelRect(0, 84, 1040, StreamPicture.liveBottom(470, 950, 24, 480))
        val normal = StreamPicture.place(scaled, normalSlot, false, null, 24)
        val editing = StreamPicture.place(scaled, aboveIme, true, 0.88, 24)

        assertEquals(470, aboveIme.bottom)
        assertEquals(normal.frame.left, editing.frame.left)
        assertEquals(normal.frame.width, editing.frame.width)
        assertEquals(normal.frame.height, editing.frame.height)
        val caretY = editing.frame.top + 0.88f * editing.frame.height
        assertTrue(caretY >= aboveIme.top + 24 && caretY <= aboveIme.bottom - 24)
        assertEquals(0.88, editing.point(500f, caretY, false)!!.second, 0.001)
        assertEquals(normal, StreamPicture.place(scaled, normalSlot, false, 0.88, 24))
    }

    @Test
    fun cropExcludesChromePadHingeAndKeyboardAndKeepsAnUnknownFieldNearTheBottom() {
        val scaled = PixelRect(40, 60, 840, 820)
        val aboveImeAndBesideHinge = PixelRect(160, 110, 720, 420)
        val editing = StreamPicture.place(scaled, aboveImeAndBesideHinge, true, null, 24)
        assertEquals(aboveImeAndBesideHinge.bottom, editing.frame.bottom)
        assertEquals(aboveImeAndBesideHinge, editing.visible)
        assertNull(editing.point(159f, 250f, false))
        assertNull(editing.point(720f, 250f, false))
        assertNull(editing.point(500f, 109f, false))
        assertNull(editing.point(500f, 420f, false))
        assertEquals((110.0 - editing.frame.top) / editing.frame.height,
            editing.point(500f, 109f, true)!!.second, 0.001)
        val covered = StreamPicture.place(scaled, PixelRect(160, 110, 720, 110), true, 0.5, 24)
        assertNull(covered.point(500f, 200f, true))
    }

    @Test
    fun terminalKeysTakeSpaceAboveTheImeOnlyOnThePicturePane() {
        val pane = PixelRect(0, 0, 840, 930)
        val bar = PixelRect(0, 8, 840, 64)
        val closed = PixelRect(0, 0, 840, StreamPicture.liveBottom(930, 930, 24, 0))
        val open = PixelRect(0, 0, 840, StreamPicture.liveBottom(490, 930, 24, 440))
        val keys = PixelRect(0, 434, 840, 490)

        assertEquals(PixelRect(0, 64, 840, 906), StreamPicture.usableSlot(pane, closed, bar, null, null))
        assertEquals(PixelRect(0, 64, 840, 434), StreamPicture.usableSlot(pane, open, bar, null, keys))
        val aboveHinge = PixelRect(0, 0, 840, 400)
        assertEquals(aboveHinge, StreamPicture.usableSlot(aboveHinge, open,
            PixelRect(0, 408, 840, 430), null, keys))

        // 100 dp remain below the hinge. The keys fit there even with the header above.
        val controls = PixelRect(0, 408, 840, 930)
        val tabletop = PixelRect(0, 0, 840, 508)
        val tabletopKeys = StreamPicture.terminalKeyStrip(controls, tabletop, bar, 56, 48, 8)
        assertEquals(PixelRect(0, 452, 840, 508), tabletopKeys)
        assertEquals(PixelRect(0, 64, 840, 400), StreamPicture.usableSlot(aboveHinge, tabletop, bar, null, tabletopKeys))
        assertNull(StreamPicture.terminalKeyStrip(controls, tabletop, PixelRect(0, 416, 840, 472), 56, 48, 8))
    }

    @Test
    fun accessibilityPanShowsOnlyDirectionsWithContentToReveal() {
        val slot = PixelRect(100, 100, 500, 400)
        val fit = StreamPicture.place(slot, slot, false, null, 0)
        assertTrue(PicturePanDirection.entries.none { it.available(fit, slot) })

        val cropped = StreamPicture.place(PixelRect(100, -200, 500, 400), slot, false, null, 0)
        assertEquals(listOf(PicturePanDirection.UP), PicturePanDirection.entries.filter { it.available(cropped, slot) })
        val (dx, dy) = PicturePanDirection.UP.step(slot)
        val moved = cropped.pan(slot, dx, dy)
        assertEquals(PixelRect(100, 40, 500, 640), moved.frame)
        val edge = moved.pan(slot, dx, dy)
        assertEquals(listOf(PicturePanDirection.DOWN), PicturePanDirection.entries.filter { it.available(edge, slot) })
    }

    @Test
    fun clipboardChipTakesTheIPhoneCorner() {
        assertEquals(OverlayCorner.TOP_TRAILING, SessionOverlay.chipCorner(landscape = true, linkLineShown = false))
        assertEquals(OverlayCorner.BOTTOM_TRAILING, SessionOverlay.chipCorner(landscape = true, linkLineShown = true))
        assertEquals(OverlayCorner.BOTTOM_TRAILING, SessionOverlay.chipCorner(landscape = false, linkLineShown = false))
        assertEquals(OverlayCorner.BOTTOM_TRAILING, SessionOverlay.chipCorner(landscape = false, linkLineShown = true))
    }

    @Test
    fun clipboardChipStaysClearOfTheBarAndTheFileCard() {
        val pane = PixelRect(0, 56, 1080, 2000)
        val bar = PixelRect(0, 56, 1080, 180)
        val card = PixelRect(300, 1700, 780, 1940)
        val top = SessionOverlay.chip(pane, bar, card, OverlayCorner.TOP_TRAILING,
            measuredWidth = 600, measuredHeight = 120, gutter = 48, gap = 12, maxWidth = 600)
        assertEquals(PixelRect(432, 192, 1032, 312), top)
        val bottom = SessionOverlay.chip(pane, bar, card, OverlayCorner.BOTTOM_TRAILING,
            measuredWidth = 600, measuredHeight = 120, gutter = 48, gap = 12, maxWidth = 600)
        assertEquals(PixelRect(432, 1568, 1032, 1688), bottom)
        assertTrue(bottom!!.bottom <= card.top - 12)
        assertEquals(PixelRect(48, 192, 648, 312), SessionOverlay.chip(pane, bar, card,
            OverlayCorner.TOP_TRAILING, 600, 120, 48, 12, rightToLeft = true, maxWidth = 600))
    }

    @Test
    fun clipboardChipClampsToThePaneAndGivesUpWhenTheBarLeavesNoRoom() {
        val pane = PixelRect(0, 0, 500, 800)
        val wide = SessionOverlay.chip(pane, null, null, OverlayCorner.BOTTOM_TRAILING,
            measuredWidth = 2000, measuredHeight = 120, gutter = 16, gap = 12, maxWidth = 2000)!!
        assertEquals(PixelRect(16, 668, 484, 788), wide)
        val short = PixelRect(0, 56, 1080, 220)
        assertNull(SessionOverlay.chip(short, null, PixelRect(0, 150, 1080, 220),
            OverlayCorner.BOTTOM_TRAILING, 600, 120, 48, 12, maxWidth = 600))
        assertNull(SessionOverlay.chip(pane, null, null, OverlayCorner.TOP_TRAILING,
            0, 120, 16, 12, maxWidth = 600))
    }
}
