package sill.protocol

import sill.protocol.DesignTokens.Action
import sill.protocol.DesignTokens.Bg
import sill.protocol.DesignTokens.Border
import sill.protocol.DesignTokens.Brand
import sill.protocol.DesignTokens.Component as C
import sill.protocol.DesignTokens.Error
import sill.protocol.DesignTokens.Fg
import sill.protocol.DesignTokens.Neutral
import sill.protocol.DesignTokens.Success
import sill.protocol.DesignTokens.Text
import sill.protocol.DesignTokens.Warning
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The generated tokens keep AppShare's rules on Galaxy: neutrals only, OLED canvas, legible pairs, grid, targets. */
class DesignTokensTest {
    @Test fun appearanceSwitchesRolesAndFollowsSystem() {
        val light = DesignTokens.Appearance.LIGHT.palette(systemIsDark = true)
        val dark = DesignTokens.Appearance.DARK.palette(systemIsDark = false)
        val custom = DesignTokens.Appearance.CUSTOM.palette(systemIsDark = false)

        assertEquals(light, DesignTokens.Appearance.SYSTEM.palette(systemIsDark = false))
        assertEquals(dark, DesignTokens.Appearance.SYSTEM.palette(systemIsDark = true))
        assertEquals(custom, DesignTokens.Appearance.CUSTOM.palette(systemIsDark = true))
        assertEquals(3, listOf(light, dark, custom).map { it.bgSurface }.distinct().size)
        assertEquals(3, listOf(light, dark, custom).map { it.actionPrimary }.distinct().size)
        for (palette in listOf(light, dark, custom)) {
            assertTrue(contrast(palette.textPrimary, palette.bgSurface) >= 4.5)
            assertTrue(contrast(palette.textOnAction, palette.actionPrimary) >= 4.5)
        }
    }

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

    /** The v2 neutral roles stay gray and keep the v1 aliases' values; hue lives only in the chroma scales. */
    @Test fun v2RolesAliasV1AndStayNeutral() {
        with(DesignTokens) {
            assertEquals(Neutral.CANVAS, Bg.CANVAS)
            assertEquals(Neutral.SURFACE, Bg.SURFACE)
            assertEquals(Neutral.CONTROL, Bg.CONTROL)
            assertEquals(Neutral.DIVIDER, Bg.CONTROL_OPEN)
            assertEquals(Neutral.DIVIDER, Border.PRIMARY)
            assertEquals(Neutral.TEXT, Text.PRIMARY)
            assertEquals(Neutral.SUPPORTING, Text.SECONDARY)
            assertEquals(Neutral.ON_ACTION, Text.ON_ACTION)
            assertEquals(Brand.S400, Action.PRIMARY)
            assertEquals(Brand.S400, Border.FOCUS)
            assertEquals(Brand.S400, Fg.BRAND)
            assertEquals(Brand.S300, Text.BRAND)
            assertEquals(Brand.S950, Bg.BRAND_SUBTLE)
            assertEquals(Error.S400, Action.DESTRUCTIVE)
            assertEquals(listOf(Success.S950, Warning.S950, Error.S950), listOf(Bg.SUCCESS_SUBTLE, Bg.WARNING_SUBTLE, Bg.ERROR_SUBTLE))
            assertEquals(listOf(Success.S300, Warning.S300, Error.S300), listOf(Text.SUCCESS, Text.WARNING, Text.ERROR))
            assertEquals(0x99000000.toInt(), Bg.SCRIM)
            assertEquals(0x1FFFFFFF, Border.SECONDARY_ON_VIDEO)
            val grays = listOf(Bg.CANVAS, Bg.SURFACE, Bg.CONTROL, Bg.CONTROL_OPEN, Text.PRIMARY, Text.SECONDARY,
                Text.TERTIARY, Text.DISABLED, Border.PRIMARY, Border.SECONDARY, Fg.PRIMARY, Fg.SECONDARY, Fg.DISABLED)
            for (c in grays) {
                val r = (c ushr 16) and 0xFF
                assertTrue(r == (c ushr 8) and 0xFF && r == c and 0xFF, "R = G = B for ${Integer.toHexString(c)}")
            }
        }
    }

    /** The pairs the shared Galaxy components draw, at the spec's floors. */
    @Test fun v2LegiblePairs() = with(DesignTokens) {
        for (fill in listOf(Action.PRIMARY, Action.PRIMARY_PRESSED, Action.DESTRUCTIVE, Action.DESTRUCTIVE_PRESSED,
            Success.S400, Warning.S400)) {
            assertTrue(contrast(Text.ON_ACTION, fill) >= 7.0, "onAction on ${Integer.toHexString(fill)}")
        }
        assertTrue(contrast(Text.BRAND, Bg.CANVAS) >= 7.0)
        assertTrue(contrast(Text.BRAND, Bg.SURFACE) >= 7.0)
        assertTrue(contrast(Action.LINK_PRESSED, Bg.CANVAS) >= 7.0)
        for (bg in listOf(Bg.CANVAS, Bg.SURFACE, Bg.CONTROL)) {
            assertTrue(contrast(Text.BRAND, bg) >= 4.5)
            assertTrue(contrast(Text.TERTIARY, bg) >= 4.5)
            assertTrue(contrast(Text.ERROR, bg) >= 4.5)
            assertTrue(contrast(Border.FOCUS, bg) >= 3.0, "focus ring on ${Integer.toHexString(bg)}")
        }
        for (status in listOf(Text.SUCCESS, Text.WARNING, Text.ERROR)) assertTrue(contrast(status, Bg.SURFACE) >= 4.5)
        // Badge labels on their fills.
        assertTrue(contrast(Brand.S200, Bg.BRAND_SUBTLE) >= 7.0)
        assertTrue(contrast(Success.S200, Bg.SUCCESS_SUBTLE) >= 7.0)
        assertTrue(contrast(Warning.S200, Bg.WARNING_SUBTLE) >= 7.0)
        assertTrue(contrast(Error.S200, Bg.ERROR_SUBTLE) >= 7.0)
        assertTrue(contrast(Text.SECONDARY, Bg.CONTROL) >= 4.5)
        // Featured-icon status glyphs on their fills.
        assertTrue(contrast(Text.SUCCESS, Bg.SUCCESS_SUBTLE) >= 4.5)
        assertTrue(contrast(Text.WARNING, Bg.WARNING_SUBTLE) >= 4.5)
        assertTrue(contrast(Text.ERROR, Bg.ERROR_SUBTLE) >= 4.5)
        assertTrue(contrast(Border.BRAND, Bg.CANVAS) >= 1.5)
    }

    /** Space 32/48, the radius scale and the component sizes stay on the 4 grid; Galaxy targets stay 48 dp. */
    @Test fun v2GeometryAndTargets() {
        with(DesignTokens.Space) { assertEquals(listOf(4, 8, 12, 16, 24, 32, 48), listOf(XS_DP, SM_DP, MD_DP, LG_DP, XL_DP, XXL_DP, XXXL_DP)) }
        with(DesignTokens.Radius) { assertEquals(listOf(4, 8, 12, 16, 24), listOf(XS_DP, SM_DP, MD_DP, LG_DP, XL_DP)) }
        assertEquals(DesignTokens.Layout.CONTROL_RADIUS_DP, DesignTokens.Radius.SM_DP)
        assertEquals(DesignTokens.Layout.CARD_RADIUS_DP, DesignTokens.Radius.MD_DP)
        run {
            val sizes = listOf(C.Button.SM_DP, C.Button.MD_ANDROID_DP, C.Button.LG_ANDROID_DP, C.Button.PAD_SM_DP, C.Button.PAD_DP,
                C.Button.ICON_DP, C.Button.ICON_GAP_DP, C.Badge.SM_DP, C.Badge.MD_DP, C.Badge.PAD_X_DP, C.Badge.GLYPH_DP,
                C.FeaturedIcon.SM_DP, C.FeaturedIcon.MD_DP, C.FeaturedIcon.LG_DP, C.FeaturedIcon.GLYPH_SM_DP,
                C.FeaturedIcon.GLYPH_MD_DP, C.FeaturedIcon.GLYPH_LG_DP, C.Chip.HEIGHT_DP, C.CodeCell.WIDTH_DP,
                C.CodeCell.HEIGHT_DP, C.Progress.HEIGHT_DP, C.EmptyState.MAX_WIDTH_DP)
            for (v in sizes) assertEquals(0, v % 4, "$v on the 4 grid")
            assertTrue(C.Button.MD_ANDROID_DP >= DesignTokens.MinTarget.ANDROID)
            assertTrue(C.Button.LG_ANDROID_DP > C.Button.MD_ANDROID_DP)
            assertTrue(C.Button.SM_DP < DesignTokens.MinTarget.ANDROID, "sm draws smaller and pads its hit area")
            assertEquals(6, C.CodeCell.COUNT)
            for (f in listOf(C.FeaturedIcon.SM_DP to C.FeaturedIcon.GLYPH_SM_DP, C.FeaturedIcon.MD_DP to C.FeaturedIcon.GLYPH_MD_DP,
                C.FeaturedIcon.LG_DP to C.FeaturedIcon.GLYPH_LG_DP)) {
                assertTrue(f.second < f.first)
            }
        }
        with(DesignTokens.Motion) { assertTrue(FAST_MS < BASE_MS && BASE_MS < SLOW_MS) }
    }

    /** The session pill's white washes, now read from tokens, round to the bytes Galaxy painted before. */
    @Test fun sessionPillWashesKeepTheirBytes() = with(DesignTokens) {
        assertEquals(0x29FFFFFF, withAlpha(Fg.PRIMARY, 0.16f))
        assertEquals(0xF2FFFFFF.toInt(), withAlpha(Fg.PRIMARY, 0.95f))
        assertEquals(0x5CFFFFFF, withAlpha(Text.PRIMARY, 0.36f))
        assertEquals(0xBFFFFFFF.toInt(), withAlpha(Fg.PRIMARY, 0.75f))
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
