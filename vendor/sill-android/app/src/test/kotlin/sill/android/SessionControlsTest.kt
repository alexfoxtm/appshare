package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import sill.protocol.DesignTokens
import sill.protocol.ScopedFrameRate
import sill.protocol.Source
import sill.protocol.WindowInfo
import sill.protocol.WindowList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class SessionControlsTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val rate = ScopedFrameRate("00000000-0000-4000-8000-000000000001", true)
    private val list = WindowList("Fixture", listOf(WindowInfo(1, "Window", "App", "test.app", 100, 100)),
        Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
        scopedWindowSwitch = rate.scope, scopedFrameRate = rate, virtualDesktop = 1)
    private val stream = StreamView(activity, {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
        onWindowFeature(null)
        onHostList(list, 1)
        frameRateOffer = { rate }
    }

    private fun openMenu(): AlertDialog {
        stream.descendants.single { it.contentDescription == "Session controls" }.performClick()
        return ShadowAlertDialog.getLatestAlertDialog()
    }

    @Test fun virtualDisplaySizesScrollAndDisconnectRemainsLastOutsideScroller() {
        val icons = stream.descendants.filterIsInstance<ImageButton>().map { it.contentDescription?.toString() }
        assertTrue(icons.contains("Switcher"))
        assertTrue(icons.contains("Disconnect"))
        assertTrue(icons.any {
            it == "Keyboard" || it == "Compose terminal text" || it?.contains("keyboard", ignoreCase = true) == true
        })
        val menu = openMenu()
        val root = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<PillMenu>().single()
        val body = root.descendants.filterIsInstance<ScrollView>().single()
        val scrollWeight = (body.layoutParams as LinearLayout.LayoutParams).weight
        assertEquals(0f, scrollWeight)
        val rows = body.descendants.filterIsInstance<TextView>().map { it.text.toString() }.toList()
        assertTrue(rows.containsAll(listOf("1920×1080", "Microphone", "Full frame rate", "Disconnect")))
        assertFalse(rows.contains("View"))
        assertFalse(rows.contains("App"))
        assertFalse(rows.contains("Session"))
        assertEquals("Disconnect", root.descendants.filterIsInstance<TextView>()
            .last { it.isShown && it.isClickable }.text.toString())
        val lead = GalaxyChrome.dp(activity, DesignTokens.Layout.GUTTER_DP)
        val pads = root.descendants.filterIsInstance<Button>().map { it.paddingStart }.toSet()
        assertEquals(setOf(lead), pads)
        val window = menu.window!!.attributes
        assertEquals(Gravity.TOP, window.gravity and Gravity.VERTICAL_GRAVITY_MASK)
        assertTrue(window.height == ViewGroup.LayoutParams.WRAP_CONTENT || window.height in 1 until 720)
        val offers = mutableListOf<Pair<ScopedFrameRate, Boolean>>()
        stream.onFullFrameRate = { grant, full -> offers.add(grant to full) }
        val toggle = body.descendants.filterIsInstance<Button>().single { it.text == "Full frame rate" }
        assertEquals(lead, toggle.paddingStart)
        assertTrue(toggle.compoundDrawablesRelative[2] != null)
        toggle.performClick()
        assertEquals(listOf(rate to false), offers)
        assertFalse(menu.isShowing)
    }

    @Test fun replacedWindowCannotDispatchOldFrameRateSwitch() {
        val menu = openMenu()
        val toggle = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<Button>()
            .single { it.text == "Full frame rate" }
        var sends = 0
        stream.onFullFrameRate = { _, _ -> sends++ }
        stream.onHostList(list.copy(active = Source.None, scopedFrameRate = null), 2)
        assertFalse(menu.isShowing)
        toggle.performClick()
        assertEquals(0, sends)
    }

    @Test fun shortMenuMeasuresToItsRows() {
        val menu = PillMenu(activity)
        val view = menu.section("View")
        view.row("Change view", ViewerGlyph.VIEWS) {}
        view.row("Fit Window", ViewerGlyph.FIT) {}
        menu.measure(
            View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.AT_MOST),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        val row = GalaxyChrome.dp(activity, DesignTokens.MinTarget.ANDROID)
        assertTrue(menu.measuredHeight > row)
        assertTrue(menu.measuredHeight < row * 5)
    }
}
