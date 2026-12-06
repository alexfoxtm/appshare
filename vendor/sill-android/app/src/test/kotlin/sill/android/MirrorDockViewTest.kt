package sill.android

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Resources
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.widget.ImageButton
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.WindowList
import java.util.concurrent.TimeUnit

/**
 * The Full Screen Mirror toolbar and Dock in a real [StreamView]: the toolbar's Fill/Fit button switches Fill to
 * Fit and back, and each choice is saved; the Dock hides 3 s after the toolbar opens it, with no other event, and
 * the idle handle fades; one display with no Spaces still has a Dock with its shortcuts, and the toolbar opens it;
 * a tap on the toolbar while the Dock is shown hides it, and the toolbar's action runs in the same tap.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class MirrorDockViewTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val saved = mutableListOf<PictureScale>()

    private fun idle(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)

    private fun StreamView.layOut() {
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
    }

    /** A Full Screen Mirror session on one display: with three desktops, or (an older Mac) with no Spaces at all. */
    private fun mirror(desktops: Boolean): StreamView {
        val spaces = if (desktops) ""","spaces":{"revision":"00000000-0000-4000-8000-000000000003","current":"102","ids":["101","102","103"]}""" else ""
        val json = """{"active":{"desktop":{}},"scopedWindow":true,"windows":[],"viewerModes":{"generation":"00000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"active":"mirror","mirror":{"display":"00000000-0000-4000-8000-000000000002","displays":[{"id":"00000000-0000-4000-8000-000000000002","name":"Display"}],"canControl":false$spaces}}}"""
        val list = WindowList.parse(json.toByteArray())!!
        val modes = list.viewerModes!!
        return StreamView(NamedStrings(activity), {}, {}, {}, {}, {}).apply {
            activity.setContentView(this)
            onMirrorScaleChange = { saved.add(it) }
            layOut()
            onWindowFeature(null)
            setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)), false)
            onHostList(list, 1)
            setViewerMirror(modes.mirrorPictureScope, gallery = false, presented = true)
            setMirrorControls(modes.mirror, pending = false, inputEnabled = false)
            setVideoSize(1920, 1080)
            layOut()
        }
    }

    private fun StreamView.dock() = descendants.filterIsInstance<DockBar>().single()
    private fun StreamView.grip() = descendants.filterIsInstance<DockGrip>().single()
    private fun StreamView.toolbarButton(label: String) =
        descendants.filterIsInstance<ImageButton>().single { it.contentDescription == label && it.isShown }
    private fun StreamView.scaleButton() = descendants.filterIsInstance<ImageButton>()
        .single { it.isShown && it.contentDescription in setOf("viewer_mirror_scale_to_fit", "viewer_mirror_scale_to_fill") }
    private fun StreamView.desktopButton() = descendants.filterIsInstance<ImageButton>()
        .single { it.isShown && it.contentDescription in setOf("viewer_dock_show", "viewer_dock_hide") }

    /** A finger down and up on [target], dispatched from the top of the view as the system does. */
    private fun StreamView.tap(target: View) {
        val box = Rect()
        target.getDrawingRect(box)
        offsetDescendantRectToMyCoords(target, box)
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, box.exactCenterX(), box.exactCenterY(), 0)
        val up = MotionEvent.obtain(now, now + 40, MotionEvent.ACTION_UP, box.exactCenterX(), box.exactCenterY(), 0)
        dispatchTouchEvent(down)
        dispatchTouchEvent(up)
        down.recycle()
        up.recycle()
        idle(50)
        layOut()
    }

    @Test fun theToolbarsScaleButtonSwitchesFillToFitAndBackAndSavesTheChoice() {
        val stream = mirror(desktops = true)
        assertEquals(PictureScale.FILL, stream.mirrorScale)
        val button = stream.scaleButton()
        assertTrue(button.isEnabled)
        button.performClick()
        assertEquals("the toolbar's Fit button fits the picture", PictureScale.FIT, stream.mirrorScale)
        assertEquals("viewer_mirror_scale_to_fill", button.contentDescription)
        // The column's caption is part of the same control.
        (button.parent as View).performClick()
        assertEquals("and Fill again", PictureScale.FILL, stream.mirrorScale)
        assertEquals("each choice is saved", listOf(PictureScale.FIT, PictureScale.FILL), saved)
    }

    @Test fun theDockHidesThreeSecondsAfterTheToolbarOpensItWithNoOtherEvent() {
        val stream = mirror(desktops = true)
        assertTrue("the handle shows when the Dock gets its tiles", stream.grip().visibility == View.VISIBLE)
        idle(2_000)
        stream.desktopButton().performClick()
        stream.layOut()
        assertEquals(View.VISIBLE, stream.dock().visibility)
        idle(2_900)
        assertEquals("still up before 3 s", View.VISIBLE, stream.dock().visibility)
        idle(600)
        assertEquals("hidden 3.5 s after the toolbar opened it", View.GONE, stream.dock().visibility)
    }

    @Test fun theIdleHandleFadesAfterItsDeadline() {
        val stream = mirror(desktops = true)
        val grip = stream.grip()
        assertTrue(grip.visibility == View.VISIBLE)
        idle(3_500)
        assertTrue("the handle stays before its deadline", grip.visibility == View.VISIBLE && grip.alpha > 0.9f)
        idle(1_500)
        assertFalse("the handle has faded 5 s after it showed (alpha ${grip.alpha})",
            grip.visibility == View.VISIBLE && grip.alpha > 0.1f)
    }

    @Test fun oneDisplayWithNoSpacesStillHasADockWithItsShortcutsAndTheToolbarOpensIt() {
        val stream = mirror(desktops = false)
        assertTrue("the handle shows", stream.grip().visibility == View.VISIBLE)
        val desktop = stream.desktopButton()
        assertTrue("the toolbar's desktop control is enabled", desktop.isEnabled)
        desktop.performClick()
        stream.layOut()
        assertEquals("it opens the Dock", View.VISIBLE, stream.dock().visibility)
        val shortcuts = stream.dock().descendants.mapNotNull { it.tag as? String }.filter { it.startsWith("shortcut:") }.toList()
        assertEquals(listOf("shortcut:scale", "shortcut:keyboard", "shortcut:settings"), shortcuts)
        val scale = stream.dock().descendants.single { it.tag == "shortcut:scale" }
        assertTrue(scale.isEnabled)
        scale.performClick()
        assertEquals("its Fill/Fit shortcut works", PictureScale.FIT, stream.mirrorScale)
    }

    @Test fun aToolbarTapWhileTheDockIsShownHidesItAndTheToolbarActionRuns() {
        val stream = mirror(desktops = true)
        stream.tap(stream.desktopButton())
        assertEquals("the toolbar's desktop control opens the Dock", View.VISIBLE, stream.dock().visibility)
        stream.tap(stream.scaleButton())
        assertEquals("a tap on the toolbar hides the Dock", View.GONE, stream.dock().visibility)
        assertEquals("and the toolbar's action runs in the same tap", PictureScale.FIT, stream.mirrorScale)
        stream.tap(stream.desktopButton())
        assertEquals(View.VISIBLE, stream.dock().visibility)
        stream.tap(stream.desktopButton())
        assertEquals("the desktop control still closes the Dock it opened", View.GONE, stream.dock().visibility)
        assertNotNull(stream.toolbarButton("viewer_dock_show"))
    }
}

/**
 * App strings for a Robolectric run with no app resources (`manifest = Config.NONE`): each one reads as its
 * resource name, so Full Screen Mirror's views can be built and a test can find a control by what it says.
 */
internal class NamedStrings(base: Context) : ContextWrapper(base) {
    private val names = R.string::class.java.fields.associate { it.getInt(null) to it.name }

    @Suppress("DEPRECATION")
    private val named = object : Resources(base.resources.assets, base.resources.displayMetrics, base.resources.configuration) {
        override fun getText(id: Int): CharSequence = names[id] ?: super.getText(id)
        override fun getText(id: Int, def: CharSequence?): CharSequence? = names[id] ?: super.getText(id, def)
        override fun getQuantityText(id: Int, quantity: Int): CharSequence = names[id] ?: super.getQuantityText(id, quantity)
    }

    override fun getResources(): Resources = named
}
