package sill.android

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Looper
import android.view.View
import android.view.ViewPropertyAnimator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens

/** The S5 shelf roles, the 10 dp gap, and the 88 by 44 grip, measured against the iPhone dock. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class DockChromeTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()

    @Test fun glassValuesGapAndGripMatchThePhone() {
        assertEquals(0x59000000, DockChrome.wash(DockChrome.BLACK, white = false))
        assertEquals(0.35f, DockChrome.BLACK)
        assertEquals(0.92f, DockChrome.SHELF)
        assertEquals(DesignTokens.Radius.XL_DP, DockChrome.RADIUS_DP)
        assertEquals(12, DockChrome.SHADOW_RADIUS_DP)
        assertEquals(4, DockChrome.SHADOW_DY_DP)
        assertEquals(10, DockChrome.GAP_DP)
        assertEquals(88, DockChrome.GRIP_WIDTH_DP)
        assertEquals(44, DockChrome.GRIP_HEIGHT_DP)
        assertEquals(36, DockChrome.GRIP_BAR_W_DP)
        assertEquals(4, DockChrome.GRIP_BAR_H_DP)
        assertEquals(250L, DockChrome.GRIP_FADE_MS)

        val glass = DockGlassDrawable(1f)
        assertEquals(DesignTokens.Radius.XL_DP.toFloat(), glass.radiusPx)
        assertEquals(0xEB202020.toInt(), glass.washColor)
        assertEquals(DesignTokens.withAlpha(DesignTokens.Bg.SURFACE, 0.92f), glass.washColor)
        assertEquals(DesignTokens.Border.SECONDARY, glass.strokeColor)
        assertEquals(DockChrome.wash(DockChrome.MATERIAL, white = true), glass.materialColor)

        val dock = DockBar(activity, {}, {}, {}, { android.graphics.drawable.ColorDrawable(Color.WHITE) })
        val current = DockTile(DockAction.Window(1), "Notes", "Notes, First", null, current = true, enabled = true)
        val other = DockTile(DockAction.Window(2), "Mail", "Mail", null, current = false, enabled = true)
        dock.show(DockItems(listOf(current, other), emptyList()), emptyList())
        dock.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        dock.layout(0, 0, dock.measuredWidth, dock.measuredHeight)
        val row = (dock.getChildAt(0) as android.widget.HorizontalScrollView).getChildAt(0) as LinearLayout
        assertEquals(12, row.paddingLeft)
        assertEquals(8, row.paddingTop)
        assertEquals(12, row.paddingRight)
        assertEquals(4, row.paddingBottom)
        assertEquals(0, (row.getChildAt(0).layoutParams as LinearLayout.LayoutParams).marginStart)
        assertEquals(10, (row.getChildAt(1).layoutParams as LinearLayout.LayoutParams).marginStart)
        assertEquals(12f, dock.elevation)
        assertEquals(46, (row.getChildAt(0) as LinearLayout).getChildAt(0).layoutParams.width)

        val currentPlate = plate(row.getChildAt(0) as LinearLayout)
        val idlePlate = plate(row.getChildAt(1) as LinearLayout)
        assertEquals(DockChrome.wash(DockChrome.TILE_FILL_CURRENT, white = true), currentPlate.color!!.defaultColor)
        assertEquals(DockChrome.wash(DockChrome.TILE_FILL, white = true), idlePlate.color!!.defaultColor)
        assertEquals(DockChrome.wash(DockChrome.TILE_STROKE_CURRENT, white = true), currentPlate.strokeColor)
        assertEquals(DockChrome.wash(DockChrome.TILE_STROKE, white = true), idlePlate.strokeColor)
        val caption = (row.getChildAt(0) as LinearLayout).getChildAt(1) as TextView
        assertEquals(DesignTokens.TypeRole.BAR_LABEL_SP.toFloat(), caption.textSize)
        assertEquals(DesignTokens.Text.SECONDARY, caption.currentTextColor)
        assertEquals(DesignTokens.Fg.BRAND, dot(row.getChildAt(0) as LinearLayout).color!!.defaultColor)
        assertEquals(View.VISIBLE, (row.getChildAt(0) as LinearLayout).getChildAt(2).visibility)
        assertEquals(View.INVISIBLE, (row.getChildAt(1) as LinearLayout).getChildAt(2).visibility)

        val shownDesktop = DockTile(DockAction.Desktop("d", "1"), "1", "Desktop 1", null, current = true, enabled = false)
        val otherDesktop = DockTile(DockAction.Desktop("d", "2"), "2", "Desktop 2", null, current = false, enabled = true)
        dock.show(DockItems(emptyList(), listOf(shownDesktop, otherDesktop)), emptyList())
        val desktops = (dock.getChildAt(0) as android.widget.HorizontalScrollView).getChildAt(0) as LinearLayout
        assertEquals(DesignTokens.Fg.PRIMARY, desktopFace(desktops.getChildAt(0) as LinearLayout).currentTextColor)
        assertEquals(DesignTokens.Fg.SECONDARY, desktopFace(desktops.getChildAt(1) as LinearLayout).currentTextColor)

        val grip = DockGrip(activity) {}
        assertEquals(88, grip.widthPx)
        assertEquals(44, grip.heightPx)
        activity.setContentView(grip, FrameLayout.LayoutParams(grip.widthPx, grip.heightPx))
        val animator = grip.animate().alpha(1f).setDuration(200L)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(250L, duration(animator))
    }

    private fun plate(column: LinearLayout): TilePlateDrawable {
        val face = column.getChildAt(0) as FrameLayout
        return (face.background as RippleDrawable).getDrawable(0) as TilePlateDrawable
    }

    private fun dot(column: LinearLayout): GradientDrawable = column.getChildAt(column.childCount - 1).background as GradientDrawable

    private fun desktopFace(column: LinearLayout): TextView = (column.getChildAt(0) as FrameLayout).getChildAt(0) as TextView

    private fun duration(animator: ViewPropertyAnimator): Long {
        val field = ViewPropertyAnimator::class.java.getDeclaredField("mDuration")
        field.isAccessible = true
        return field.getLong(animator)
    }
}
