package sill.android

import android.app.Activity
import android.view.View
import android.widget.Button
import android.widget.Switch
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class PillMenuRowTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }

    @Test fun checksDestructiveRowsAndOneSubmenu() {
        val menu = PillMenu(activity)
        activity.setContentView(menu)
        val sent = mutableListOf<Boolean>()
        val view = menu.section("View")
        val rate = view.toggle("Full frame rate", true, ViewerGlyph.FRAME_RATE) { sent.add(it) }
        val app = menu.section("App")
        val menus = app.submenu("TwinDesk menus", ViewerGlyph.APP_MENU, listOf(
            PillMenuRow("File", ViewerGlyph.APP_MENU),
        ))
        val close = menu.footerRow("Close Window", ViewerGlyph.CLOSE) {}

        val groups = menu.rowModel()
        assertEquals(true, groups[0].single().checked)
        assertEquals(listOf("File"), groups[1].single().submenu.map { it.title })
        assertTrue(groups[2].single().destructive)
        assertTrue(menu.descendants.none { it is Switch })
        assertTrue(rate.compoundDrawablesRelative[2] != null)
        assertEquals(PillMenu.DESTRUCTIVE, close.currentTextColor)
        assertEquals(PillMenu.ROW_TEXT_SP, close.textSize, 0.1f)

        rate.performClick()
        assertEquals(listOf(false), sent)
        assertEquals(false, menu.rowModel()[0].single().checked)
        assertNull(rate.compoundDrawablesRelative[2])

        assertTrue(menus.compoundDrawablesRelative[2] != null)
        menus.performClick()
        val shown = menu.descendants.filterIsInstance<Button>().filter { it.isShown }.map { it.text.toString() }
        assertTrue(shown.contains("File"))
        assertFalse(shown.contains("Close Window"))

        menu.measure(
            View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.AT_MOST),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        assertTrue(menu.measuredWidth < GalaxyChrome.dp(activity, 320))
    }
}
