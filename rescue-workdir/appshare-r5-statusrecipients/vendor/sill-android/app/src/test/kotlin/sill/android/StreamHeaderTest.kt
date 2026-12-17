package sill.android

import org.junit.Assert.assertEquals
import org.junit.Test
import sill.protocol.FoldPosture
import sill.protocol.HingeBand
import sill.protocol.PixelRect

class StreamHeaderTest {
    @Test fun sameSizeBookUpdateUsesActualBarBoundsInReadingOrder() {
        val bar = PixelRect(28, 130, 2400, 400)
        val band = HingeBand(1182, 0, 1242, 1080, vertical = true, halfOpen = true, occludes = false)
        val full = FoldPosture.layout(2424, 1080, null)
        val book = FoldPosture.layout(2424, 1080, band)
        val pages = listOf(bar.copy(right = 1182), bar.copy(left = 1242))
        assertEquals(emptyList<PixelRect>(), headerPages(bar, full, rtl = false))
        assertEquals(pages, headerPages(bar, book, rtl = false))
        assertEquals(pages.reversed(), headerPages(bar, book, rtl = true))
        assertEquals(pages.takeLast(1), headerPages(bar.copy(left = 1242), book, rtl = false))
    }

    @Test fun asymmetricPagesKeepFullTargetsAfterCutoutsAndGutters() {
        val bounds = PixelRect(92, 28, 817, 924)
        val book = FoldPosture.layout(838, 950, HingeBand(192, 0, 252, 950, true, true))
        val narrow = PixelRect(92, 28, 192, 924)
        val wide = PixelRect(252, 28, 817, 924)
        for (rtl in listOf(false, true)) {
            val pages = headerPages(bounds, book, rtl)
            for (minimum in listOf(2 * 29 + 9 + 117, 2 * 39 + 117)) {
                assertEquals(wide, controlsPane(pages, minimum, 390))
                assertEquals(wide, controlsPane(pages, minimum, 950))
            }
        }
        assertEquals(narrow, controlsPane(listOf(narrow, wide), narrow.width, narrow.height))
    }

    @Test fun lastActionMovesToOverflowUntilAWholeSlotFits() {
        // 117 px touch target plus 10 px gap. Reserve one slot for Session controls.
        val step = 127
        assertEquals(2, inlineActionCount(3 * step + 10 + 7, step, 4))
        assertEquals(2, inlineActionCount(4 * step - 1, step, 4))
        assertEquals(3, inlineActionCount(4 * step, step, 4))
        assertEquals(0, inlineActionCount(step - 1, step, 4))
        assertEquals(1, inlineActionCount(5 * step, step, 1))
    }
}
