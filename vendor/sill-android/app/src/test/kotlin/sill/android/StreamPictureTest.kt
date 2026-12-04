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
    fun windowPreviewsUseUpperLetterboxOrBorrowOnlyTheMissingSpace() {
        val slot = PixelRect(0, 80, 390, 700)
        val ordinary = StreamPicture.place(PixelRect(0, 192, 390, 588), slot, false, null, 0)
        val (upper, unchanged) = ordinary.previewRailPlacement(slot, 248, 86, 16, 8, canShift = true)!!
        assertEquals(PixelRect(16, 98, 374, 184), upper)
        assertEquals(0, unchanged)
        assertEquals(ordinary, ordinary.shiftDown(slot, unchanged))

        val taller = StreamPicture.place(PixelRect(0, 160, 390, 620), slot, false, null, 0)
        val (rail, shift) = taller.previewRailPlacement(slot, 248, 86, 16, 8, canShift = true)!!
        val picture = taller.shiftDown(slot, shift)
        assertEquals(PixelRect(16, 88, 374, 174), rail)
        assertEquals(22, shift)
        assertEquals(PixelRect(0, 182, 390, 642), picture.frame)
        assertEquals(picture.frame, picture.visible)
        assertEquals(taller.point(195f, 390f, false), picture.point(195f, 412f, false))
        assertNull(picture.point(195f, rail.bottom - 1f, false))
    }

    @Test
    fun windowPreviewsDoNotClaimThePictureOrAnotherPaneWhenSpaceIsTight() {
        val slot = PixelRect(0, 80, 390, 700)
        val filling = StreamPicture.place(PixelRect(0, 120, 390, 660), slot, false, null, 0)
        assertNull(filling.previewRailPlacement(slot, 248, 86, 16, 8, canShift = true))

        val zoomed = StreamPicture.place(PixelRect(-40, 160, 430, 620), slot, false, null, 0)
        assertNull(zoomed.previewRailPlacement(slot, 248, 86, 16, 8, canShift = false))

        val pane = PixelRect(420, slot.top, 690, slot.bottom)
        val fitted = StreamPicture.place(PixelRect(420, 192, 690, 588), pane, false, null, 0)
        assertNull(fitted.previewRailPlacement(pane, 248, 86, 16, 8, canShift = true))
    }

    @Test
    fun sillPreviewRailPreservesAnAvailableLetterboxAndReservesSpaceForFullPictures() {
        val slot = PixelRect(0, 80, 390, 700)
        val letterboxed = StreamPicture.place(PixelRect(0, 192, 390, 588), slot, false, null, 0)
        val natural = letterboxed.previewRailLayout(slot, 236, 86, 16, 8, 48, reuseLetterbox = true)!!
        assertEquals(MirrorPreviewLayout(PixelRect(16, 80, 374, 166), 0, 0), natural)

        val full = StreamPicture.place(slot, slot, false, null, 0)
        val reserved = full.previewRailLayout(slot, 236, 86, 16, 8, 48, reuseLetterbox = true)!!
        assertEquals(MirrorPreviewLayout(PixelRect(16, 80, 374, 166), 86, 0), reserved)
        val desktopSlot = slot.copy(top = slot.top + reserved.pictureInset)
        val desktop = StreamPicture.place(desktopSlot, desktopSlot, false, null, 0)
        assertEquals(0.5 to 0.5, desktop.point(195f, 433f, false))
        assertNull(desktop.point(195f, reserved.rail.bottom - 1f, false))

        assertEquals(reserved, full.previewRailLayout(slot, 236, 86, 16, 8, 48, reuseLetterbox = false))
    }

    @Test
    fun sillPreviewRailLeavesUsablePictureAndFoldPaneSpace() {
        val narrow = PixelRect(420, 80, 660, 700)
        val picture = StreamPicture.place(narrow, narrow, false, null, 0)
        assertNull(picture.previewRailLayout(narrow, 236, 86, 16, 8, 48, reuseLetterbox = false))
        val short = PixelRect(0, 80, 390, 200)
        assertNull(picture.previewRailLayout(short, 236, 86, 16, 8, 48, reuseLetterbox = false))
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
}
