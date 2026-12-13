package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.PixelRect
import kotlin.math.abs

/**
 * Full Screen Mirror's Fill and Fit on the qualified screens: the 13-inch iPad both ways, the Galaxy Fold's cover
 * and inner screens, and the iPhone Duo closed, open and half folded. Each pane is the picture's room under the
 * toolbar, offset from the screen's corner the way the toolbar and a fold leave it.
 */
class PictureFillTest {
    private data class Pane(val name: String, val room: PixelRect)

    private val panes = listOf(
        Pane("iPad 13-inch landscape", PixelRect(0, 88, 1376, 1032)),
        Pane("iPad 13-inch portrait", PixelRect(0, 88, 1032, 1376)),
        Pane("Fold cover", PixelRect(0, 276, 1080, 2520)),
        Pane("Fold inner", PixelRect(0, 276, 1968, 2184)),
        Pane("Fold inner sideways", PixelRect(0, 240, 2184, 1968)),
        Pane("Fold inner half folded, upper page", PixelRect(0, 240, 2184, 940)),
        Pane("Duo closed", PixelRect(0, 66, 382, 744)),
        Pane("Duo closed sideways", PixelRect(0, 66, 594, 532)),
        Pane("Duo open", PixelRect(0, 66, 951, 669)),
        Pane("Duo open upright", PixelRect(0, 66, 669, 951)),
        Pane("Duo half folded, upper page", PixelRect(0, 66, 669, 455)),
        Pane("Duo half folded, book page", PixelRect(496, 66, 951, 669)),
    )

    /** A MacBook's panel at its own pixels and a 16:9 display. */
    private val videos = listOf(3024 to 1964, 1920 to 1080)

    private fun box(rect: PixelRect) = PictureBox.of(rect)

    private fun covers(frame: PixelRect, room: PixelRect) =
        frame.left <= room.left + 1 && frame.top <= room.top + 1 && frame.right >= room.right - 1 && frame.bottom >= room.bottom - 1

    private fun inside(frame: PixelRect, room: PixelRect) =
        frame.left >= room.left - 1 && frame.top >= room.top - 1 && frame.right <= room.right + 1 && frame.bottom <= room.bottom + 1

    private fun near(a: Int, b: Int) = abs(a - b) <= 1

    private fun flushAcross(frame: PixelRect, room: PixelRect) = near(frame.left, room.left) && near(frame.right, room.right)
    private fun flushDown(frame: PixelRect, room: PixelRect) = near(frame.top, room.top) && near(frame.bottom, room.bottom)

    private fun aspect(frame: PixelRect) = frame.width.toDouble() / frame.height

    @Test
    fun fillCoversEveryPaneAndCropsOnlyTwoEdges() {
        for ((name, room) in panes) for ((w, h) in videos) {
            val frame = PictureFill.frame(box(room), w, h, PictureScale.FILL, 1f, 0f, 0f)
            assertTrue("$name ${w}x$h: $frame covers $room", covers(frame, room))
            assertTrue("$name ${w}x$h: $frame meets two opposite edges of $room", flushAcross(frame, room) || flushDown(frame, room))
            assertEquals("$name ${w}x$h keeps the Mac's shape", w.toDouble() / h, aspect(frame), 0.01)
        }
    }

    @Test
    fun fitShowsTheWholePictureWithBarsOnTwoSidesAtMost() {
        for ((name, room) in panes) for ((w, h) in videos) {
            val frame = PictureFill.frame(box(room), w, h, PictureScale.FIT, 1f, 0f, 0f)
            assertTrue("$name ${w}x$h: $frame inside $room", inside(frame, room))
            assertTrue("$name ${w}x$h: $frame meets two opposite edges of $room", flushAcross(frame, room) || flushDown(frame, room))
            assertEquals(w.toDouble() / h, aspect(frame), 0.01)
        }
    }

    @Test
    fun fillOnANearlySquareFoldNeedsNoBarsWhereFitLeavesWideOnes() {
        val inner = panes.single { it.name == "Fold inner" }.room
        val fit = PictureFill.frame(box(inner), 3024, 1964, PictureScale.FIT, 1f, 0f, 0f)
        val fill = PictureFill.frame(box(inner), 3024, 1964, PictureScale.FILL, 1f, 0f, 0f)
        assertTrue("Fit letterboxes the inner screen", inner.height - fit.height > inner.height / 4)
        assertTrue("Fill meets the top and bottom", near(fill.top, inner.top) && near(fill.bottom, inner.bottom))
        assertTrue(PictureFill.coverZoom(box(inner), 3024, 1964) > 1.4f)
        assertEquals(1f, PictureFill.coverZoom(box(PixelRect(0, 0, 3024, 1964)), 3024, 1964), 0.0001f)
    }

    @Test
    fun panningAFilledPictureNeverShowsBlack() {
        val pushes = listOf(-100_000f to 0f, 100_000f to 0f, 0f to -100_000f, 0f to 100_000f,
            -100_000f to -100_000f, 100_000f to 100_000f, 37f to -11f)
        for ((name, room) in panes) for ((w, h) in videos) for ((dx, dy) in pushes) {
            val (x, y) = PictureFill.clampPan(box(room), box(room), w, h, PictureScale.FILL, 1f, dx, dy)
            val frame = PictureFill.frame(box(room), w, h, PictureScale.FILL, 1f, x, y)
            assertTrue("$name ${w}x$h pushed ($dx, $dy): $frame covers $room", covers(frame, room))
        }
        // All the way along the cropped axis, the picture's own edge meets the pane's.
        val cover = panes.single { it.name == "Fold cover" }.room
        val (left, _) = PictureFill.clampPan(box(cover), box(cover), 3024, 1964, PictureScale.FILL, 1f, 100_000f, 0f)
        assertTrue(near(PictureFill.frame(box(cover), 3024, 1964, PictureScale.FILL, 1f, left, 0f).left, cover.left))
        val (right, _) = PictureFill.clampPan(box(cover), box(cover), 3024, 1964, PictureScale.FILL, 1f, -100_000f, 0f)
        assertTrue(near(PictureFill.frame(box(cover), 3024, 1964, PictureScale.FILL, 1f, right, 0f).right, cover.right))
        // The axis that already fits does not move.
        val (_, still) = PictureFill.clampPan(box(cover), box(cover), 3024, 1964, PictureScale.FILL, 1f, 0f, 100_000f)
        assertEquals(0f, still, 0.5f)
    }

    @Test
    fun aPinchZoomsInFromFillAndStillCovers() {
        for ((name, room) in panes) {
            val fill = PictureFill.frame(box(room), 3024, 1964, PictureScale.FILL, 1f, 0f, 0f)
            val zoomed = PictureFill.frame(box(room), 3024, 1964, PictureScale.FILL, 2.5f, 0f, 0f)
            assertTrue(name, zoomed.width > fill.width * 2 && zoomed.height > fill.height * 2)
            for ((dx, dy) in listOf(-50_000f to 50_000f, 50_000f to -50_000f)) {
                val (x, y) = PictureFill.clampPan(box(room), box(room), 3024, 1964, PictureScale.FILL, 2.5f, dx, dy)
                assertTrue(name, covers(PictureFill.frame(box(room), 3024, 1964, PictureScale.FILL, 2.5f, x, y), room))
            }
        }
        assertEquals(1f, PictureFill.clampZoom(0.4f), 0f)
        assertEquals(PictureFill.MAX_ZOOM, PictureFill.clampZoom(40f), 0f)
        assertEquals(1f, PictureFill.clampZoom(Float.NaN), 0f)
    }

    @Test
    fun aZoomedFitPictureCoversOnlyTheAxesItOutgrew() {
        val portrait = panes.single { it.name == "iPad 13-inch portrait" }.room
        // At 1.2× a 16:10 picture is still shorter than the upright pane, so it stays centred top to bottom.
        val (x, y) = PictureFill.clampPan(box(portrait), box(portrait), 3024, 1964, PictureScale.FIT, 1.2f, 100_000f, 100_000f)
        val frame = PictureFill.frame(box(portrait), 3024, 1964, PictureScale.FIT, 1.2f, x, y)
        assertTrue(near(frame.left, portrait.left))
        assertEquals(0f, y, 0.5f)
        assertTrue(frame.top > portrait.top && frame.bottom < portrait.bottom)
        // At 1× Fit has nothing to pan.
        assertEquals(0f to 0f, PictureFill.clampPan(box(portrait), box(portrait), 3024, 1964, PictureScale.FIT, 1f, 300f, -300f))
    }

    @Test
    fun theScaleIsRememberedByItsKeyAndFillIsTheDefault() {
        assertEquals(PictureScale.FILL, PictureScale.DEFAULT)
        assertEquals(PictureScale.FILL, PictureScale.of(null))
        assertEquals(PictureScale.FILL, PictureScale.of("stretch"))
        assertEquals(PictureScale.FIT, PictureScale.of(PictureScale.FIT.key))
        assertEquals(PictureScale.FIT, PictureScale.FILL.toggled())
        assertEquals(PictureScale.FILL, PictureScale.FIT.toggled())
    }

    @Test
    fun unknownSizesFallBackToTheWholeRoomCentre() {
        val room = PixelRect(10, 20, 110, 220)
        assertEquals(1f, PictureFill.coverZoom(box(room), 0, 0), 0f)
        val frame = PictureFill.frame(box(room), 0, 0, PictureScale.FILL, 1f, 0f, 0f)
        assertEquals(0, frame.width)
        assertEquals(1f, PictureFill.coverZoom(box(PixelRect(0, 0, 0, 0)), 3024, 1964), 0f)
    }

    @Test
    fun widePictureAspectFitsThePaneAndRefitsWhenTheKeyboardInsetChanges() {
        assertEquals(PictureScale.FIT, PictureFill.windowShareScale)
        val pane = PixelRect(0, 0, 1366, 1024)
        val wideW = 1920
        val wideH = 1080
        val open = PictureFill.frame(box(pane), wideW, wideH, PictureScale.FIT, 1f, 0f, 0f)
        val fittedHeight = 1366.0 * wideH / wideW
        val bar = (1024.0 - fittedHeight) / 2.0
        assertTrue("open picture stays inside the pane", inside(open, pane))
        assertTrue("open picture touches the left and right", flushAcross(open, pane))
        assertEquals("open bars are only the aspect remainder", bar, open.top.toDouble(), 1.0)
        assertEquals(bar, (pane.bottom - open.bottom).toDouble(), 1.0)
        assertTrue(bar > 1.0)

        val band = PixelRect(0, 0, 1366, 684)
        val docked = PictureFill.frame(box(band), wideW, wideH, PictureScale.FIT, 1f, 0f, 0f)
        val fittedWidth = 684.0 * wideW / wideH
        val side = (1366.0 - fittedWidth) / 2.0
        assertTrue("keyboard picture stays inside the band", inside(docked, band))
        assertTrue("keyboard picture touches the top and bottom", flushDown(docked, band))
        assertEquals("keyboard bars are only the aspect remainder", side, docked.left.toDouble(), 1.0)
        assertEquals(side, (band.right - docked.right).toDouble(), 1.0)
        assertTrue(side > 1.0)
        assertEquals(open, PictureFill.frame(box(pane), wideW, wideH, PictureScale.FIT, 1f, 0f, 0f))

        val fitted = StreamPicture.place(open, pane, false, null, 0)
        assertNotNull(fitted.point(open.left + open.width / 2f, open.top + open.height / 2f, false))
        assertNull(fitted.point(pane.left + pane.width / 2f, open.top - 2f, false))

        val narrowW = 800
        val narrowH = 1400
        val openFit = PictureFill.frame(box(pane), narrowW, narrowH, PictureFill.windowShareScale, 1f, 0f, 0f)
        val bandFit = PictureFill.frame(box(band), narrowW, narrowH, PictureFill.windowShareScale, 1f, 0f, 0f)
        assertTrue("narrow window is whole in the open pane", inside(openFit, pane) && flushDown(openFit, pane))
        assertTrue("narrow window is whole in the keyboard band", inside(bandFit, band) && flushDown(bandFit, band))
        assertEquals(openFit, PictureFill.frame(box(pane), narrowW, narrowH, PictureFill.windowShareScale, 1f, 0f, 0f))
        assertEquals(narrowW.toDouble() / narrowH, aspect(openFit), 0.01)
        assertEquals(narrowW.toDouble() / narrowH, aspect(bandFit), 0.01)
        val fittedNarrow = StreamPicture.place(openFit, pane, false, null, 0)
        assertNotNull(fittedNarrow.point(pane.left + pane.width / 2f, pane.top + pane.height / 2f, false))
        assertNull(fittedNarrow.point(openFit.left - 4f, pane.top + pane.height / 2f, false))

        val matched = PictureFill.frame(box(pane), 1366, 1024, PictureScale.FILL, 1f, 0f, 0f)
        val matchedFit = PictureFill.frame(box(pane), 1366, 1024, PictureScale.FIT, 1f, 0f, 0f)
        assertEquals(matched, matchedFit)
    }

    @Test
    fun windowShareMinimumZoomIsAspectFitNotCover() {
        // A window whose shape is not the pane's, on every qualified pane: the least zoom a pinch can reach is
        // the aspect fit, the whole window with bars only where the shapes differ, never the cover crop.
        val windows = listOf(800 to 1400, 1440 to 900, 1920 to 1080)
        for (pane in panes) {
            for ((w, h) in windows) {
                val room = box(pane.room)
                val least = PictureFill.clampZoom(0.01f)
                val frame = PictureFill.frame(room, w, h, PictureFill.windowShareScale, least, 0f, 0f)
                val fit = PictureFill.fitted(room, w, h)
                assertTrue("${pane.name} ${w}x$h: the minimum is the aspect fit",
                    near(frame.left, fit.left.toInt()) && near(frame.top, fit.top.toInt()) &&
                        near(frame.right, fit.right.toInt()) && near(frame.bottom, fit.bottom.toInt()))
                assertTrue("${pane.name} ${w}x$h: whole", inside(frame, pane.room))
                assertTrue("${pane.name} ${w}x$h: bars only on one axis",
                    flushAcross(frame, pane.room) || flushDown(frame, pane.room))
                val cover = PictureFill.frame(room, w, h, PictureScale.FILL, 1f, 0f, 0f)
                if (PictureFill.coverZoom(room, w, h) > 1.01f) {
                    assertTrue("${pane.name} ${w}x$h: the minimum is smaller than the cover",
                        frame.width < cover.width || frame.height < cover.height)
                }
                val (panX, panY) = PictureFill.clampPan(room, room, w, h, PictureFill.windowShareScale, least, 40f, -40f)
                assertEquals("${pane.name} ${w}x$h: the fitted window stays centred", 0f, panX, 0.5f)
                assertEquals(0f, panY, 0.5f)
            }
        }
    }
}
