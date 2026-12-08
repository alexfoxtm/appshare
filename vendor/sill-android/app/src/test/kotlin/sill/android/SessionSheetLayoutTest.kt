package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Rect
import android.graphics.drawable.ColorDrawable
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens
import sill.protocol.HingeBand

/** The settings pane's centred column, pinned Disconnect, and fold split. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w1280dp-h900dp-mdpi")
class SessionSheetLayoutTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }

    @Test fun centredColumnPinsDisconnect() {
        val place = SettingsPaneLayout.place(1200, 800, 1f, 0, null, false)
        assertEquals(SettingsPaneLayout.Arrangement.ONE_COLUMN, place.arrangement)
        assertEquals(600, place.columnWidth)
        assertEquals(300, place.columnLeft)
        assertEquals(800 - 16, place.disconnectBottom)
        assertTrue(place.columnLeft >= SettingsPaneLayout.MARGIN_DP)
        assertEquals(place.columnLeft, place.disconnectLeft)
        assertEquals(place.columnWidth, place.disconnectWidth)

        val withInset = SettingsPaneLayout.place(1200, 800, 1f, 34, null, false)
        assertEquals(800 - 34, withInset.disconnectBottom)

        val sheet = sheet()
        layout(sheet, 1200, 800)
        val column = bounds(sheet, sheet.body)
        val disconnect = button(sheet, "Disconnect")
        assertEquals(600, column.width())
        assertEquals(300, column.left)
        assertEquals(800 - 16, disconnect.bottom)
        assertTrue(disconnect.top >= scroller(sheet).bottom)
        assertFalse(inside(scroller(sheet), disconnect))
        assertFalse(inside(scroller(sheet), text(sheet, "Settings")))
        assertEquals(1200, sheet.measuredWidth)
        assertTrue(sheet.background is ColorDrawable)
    }

    @Test fun bookFoldSplitsIntoTwoColumns() {
        val hinge = HingeBand(480, 0, 520, 800, vertical = true, halfOpen = true)
        val place = SettingsPaneLayout.place(1000, 800, 1f, 0, hinge, false)
        assertEquals(SettingsPaneLayout.Arrangement.TWO_COLUMNS, place.arrangement)
        assertEquals(448, place.columnWidth)
        assertEquals(16, place.columnLeft)
        assertTrue(place.columnLeft + place.columnWidth <= hinge.left)
        assertTrue(place.deviceLeft >= hinge.right)
        assertEquals(800 - 16, place.disconnectBottom)
        assertTrue(place.disconnectLeft + place.disconnectWidth <= hinge.left)

        val sheet = sheet()
        sheet.settingsHinge = hinge
        layout(sheet, 1000, 800)
        val column = bounds(sheet, sheet.body)
        val disconnect = button(sheet, "Disconnect")
        assertTrue(column.right <= hinge.left)
        assertTrue(disconnect.right <= hinge.left)
        assertEquals(800 - 16, disconnect.bottom)
        assertTrue(disconnect.top >= scroller(sheet).bottom)
    }

    @Test fun tabletopFoldSplitsIntoTwoPages() {
        val hinge = HingeBand(0, 400, 800, 440, vertical = false, halfOpen = true)
        val place = SettingsPaneLayout.place(800, 900, 1f, 0, hinge, false)
        assertEquals(SettingsPaneLayout.Arrangement.TWO_PAGES, place.arrangement)
        assertEquals(600, place.columnWidth)
        assertEquals(100, place.columnLeft)
        assertEquals(400, place.columnBottom)
        assertTrue(place.deviceTop >= hinge.bottom)
        assertEquals(400 - 12, place.disconnectBottom)

        val sheet = sheet()
        sheet.settingsHinge = hinge
        layout(sheet, 800, 900)
        val disconnect = button(sheet, "Disconnect")
        assertEquals(400 - 12, disconnect.bottom)
        assertTrue(scroller(sheet).bottom <= hinge.top)
        assertTrue(disconnect.top >= scroller(sheet).bottom)
        assertTrue(bounds(sheet, sheet.body).bottom <= hinge.top)
    }

    @Test fun settingsPaneFillsTheScreenInsteadOfTheModalCard() {
        val sheet = sheet()
        val dialog = AlertDialog.Builder(activity).setView(sheet).create()
        GalaxyChrome.show(dialog, sheet = true)
        shadowOf(Looper.getMainLooper()).idle()
        val params = dialog.window!!.attributes
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, params.width)
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, params.height)
        assertEquals(0, params.x)
        assertEquals(0, params.y)
        assertTrue(dialog.window!!.decorView.background is ColorDrawable)
        val fill = dialog.window!!.decorView.background as ColorDrawable
        assertEquals(DesignTokens.Neutral.CANVAS, fill.color)
    }

    private fun sheet(): SessionSheet {
        val panel = SessionSheet(activity)
        panel.settingsHeader("Mac") {}
        panel.group("Audio").addView(panel.command("Check Sound") {})
        panel.disconnectFooter("Disconnect") {}
        return panel
    }

    private fun layout(sheet: SessionSheet, width: Int, height: Int) {
        val exactW = View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY)
        val exactH = View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
        sheet.measure(exactW, exactH)
        sheet.layout(0, 0, width, height)
    }

    private fun scroller(sheet: SessionSheet) = sheet.getChildAt(1)

    private fun button(sheet: SessionSheet, label: String) =
        views(sheet).filterIsInstance<Button>().first { it.text == label }

    private fun text(sheet: SessionSheet, label: String) =
        views(sheet).filterIsInstance<TextView>().first { it.text == label }

    private fun bounds(sheet: SessionSheet, child: View): Rect {
        val rect = Rect(0, 0, child.width, child.height)
        sheet.offsetDescendantRectToMyCoords(child, rect)
        return rect
    }

    private fun inside(ancestor: View, child: View): Boolean {
        var parent = child.parent
        while (parent is View) {
            if (parent === ancestor) return true
            parent = parent.parent
        }
        return false
    }

    private fun views(root: View): Sequence<View> = sequence {
        yield(root)
        if (root is ViewGroup) {
            for (index in 0 until root.childCount) yieldAll(views(root.getChildAt(index)))
        }
    }
}
