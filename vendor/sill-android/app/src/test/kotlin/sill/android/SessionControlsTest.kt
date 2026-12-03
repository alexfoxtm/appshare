package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.view.View
import android.view.ViewGroup
import android.widget.ScrollView
import android.widget.Switch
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
        val menu = openMenu()
        val root = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<SessionSheet>().single()
        val body = root.descendants.filterIsInstance<ScrollView>().single()
        val rows = body.descendants.filterIsInstance<TextView>().map { it.text.toString() }.toList()
        assertTrue("1920×1080" in rows)
        assertFalse("Disconnect" in rows)
        assertEquals("Disconnect", root.descendants.filterIsInstance<TextView>()
            .last { it.isShown && it.isClickable }.text.toString())
        val offers = mutableListOf<Pair<ScopedFrameRate, Boolean>>()
        stream.onFullFrameRate = { grant, full -> offers.add(grant to full) }
        val toggle = body.descendants.filterIsInstance<Switch>().single()
        assertTrue(toggle.isChecked)
        toggle.performClick()
        assertEquals(listOf(rate to false), offers)
        assertFalse(menu.isShowing)
    }

    @Test fun replacedWindowCannotDispatchOldFrameRateSwitch() {
        val menu = openMenu()
        val toggle = (menu.window!!.decorView as ViewGroup).descendants.filterIsInstance<Switch>().single()
        var sends = 0
        stream.onFullFrameRate = { _, _ -> sends++ }
        stream.onHostList(list.copy(active = Source.None, scopedFrameRate = null), 2)
        assertFalse(menu.isShowing)
        toggle.performClick()
        assertEquals(0, sends)
    }
}
