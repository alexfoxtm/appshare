package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The generated tokens keep AppShare's rules on Galaxy: neutrals only, OLED canvas, legible pairs, grid, targets. */
class DesignTokensTest {
    private val neutrals = with(DesignTokens.Neutral) {
        listOf(CANVAS, SURFACE, CONTROL, DIVIDER, SUPPORTING, TEXT, ACTION, ON_ACTION)
    }

    @Test fun neutralsOnlyAndOpaque() {
        for (c in neutrals + DesignTokens.State.ACTION_PRESSED) {
            assertEquals(0xFF, (c ushr 24) and 0xFF, "opaque")
            val r = (c ushr 16) and 0xFF
            assertTrue(r == (c ushr 8) and 0xFF && r == c and 0xFF, "R = G = B for ${Integer.toHexString(c)}")
        }
        assertEquals(0xFF000000.toInt(), DesignTokens.Neutral.CANVAS)
        assertEquals(0xFFFFFF, DesignTokens.State.PRESS_OVERLAY and 0xFFFFFF)
        assertTrue(((DesignTokens.State.PRESS_OVERLAY ushr 24) and 0xFF) in 1..254)
    }

    @Test fun legiblePairs() = with(DesignTokens.Neutral) {
        for (bg in listOf(CANVAS, SURFACE, CONTROL)) {
            assertTrue(contrast(TEXT, bg) >= 7.0)
            assertTrue(contrast(SUPPORTING, bg) >= 4.5)
        }
        assertTrue(contrast(ON_ACTION, ACTION) >= 7.0)
        assertTrue(contrast(ON_ACTION, DesignTokens.State.ACTION_PRESSED) >= 7.0)
        assertTrue(contrast(DIVIDER, SURFACE) >= 1.5)
    }

    @Test fun gridAndTargets() = with(DesignTokens.Layout) {
        val scale = listOf(4, 8, 12, 16, 24)
        with(DesignTokens.Space) { assertEquals(scale, listOf(XS_DP, SM_DP, MD_DP, LG_DP, XL_DP)) }
        for (v in listOf(GUTTER_DP, ICON_GAP_DP, LINE_GAP_DP, WINDOW_PADDING_DP)) assertTrue(v in scale)
        for (v in listOf(ICON_SLOT_DP, ACCESSORY_SLOT_DP, TEXT_RAIL_DP, ROW_MIN_HEIGHT_DP, CONTROL_RADIUS_DP, CARD_RADIUS_DP)) {
            assertEquals(0, v % 4)
        }
        assertEquals(GUTTER_DP + ICON_SLOT_DP + ICON_GAP_DP, TEXT_RAIL_DP)
        assertTrue(DesignTokens.MinTarget.ANDROID >= 48 && ROW_MIN_HEIGHT_DP >= DesignTokens.MinTarget.ANDROID)
        assertEquals(0xB3FFFFFF.toInt(), DesignTokens.withAlpha(DesignTokens.Neutral.TEXT, 0.7f))
    }

    private fun contrast(a: Int, b: Int): Double {
        fun lum(c: Int): Double {
            fun ch(v: Int) = (v / 255.0).let { if (it <= 0.04045) it / 12.92 else Math.pow((it + 0.055) / 1.055, 2.4) }
            return 0.2126 * ch((c ushr 16) and 0xFF) + 0.7152 * ch((c ushr 8) and 0xFF) + 0.0722 * ch(c and 0xFF)
        }
        val hi = maxOf(lum(a), lum(b)); val lo = minOf(lum(a), lum(b))
        return (hi + 0.05) / (lo + 0.05)
    }
}
