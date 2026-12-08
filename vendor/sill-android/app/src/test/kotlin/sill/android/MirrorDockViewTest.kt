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
import android.view.inputmethod.InputMethodManager
import android.widget.ImageButton
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
 * Full Screen Mirror in a real [StreamView]. The glass dock, its grip, and its hit area do not render.
 * The toolbar's Fill/Fit and Keyboard still act. An older Mac's view-only offer follows the same rule.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class MirrorDockViewTest {
    private val controller = Robolectric.buildActivity(Activity::class.java).setup()
    private val activity = controller.get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val saved = mutableListOf<PictureScale>()
    private val sent = mutableListOf<Map<String, Any?>>()
    private val displayPicks = mutableListOf<String>()
    private val spacePicks = mutableListOf<String>()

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

    /**
     * A Full Screen Mirror offer: [desktops] Spaces on the shown display, [displays] displays, a control grant with
     * [control]. Without [metadata] it is an older Mac's view-only offer (before the nested `mirror` metadata): an
     * active scoped desktop and a mode generation only.
     */
    private fun offer(desktops: Int = 3, current: Int = 2, displays: Int = 1, control: Boolean = false,
                      metadata: Boolean = true, dock: Boolean = false): WindowList {
        val ids = (1..desktops).joinToString(",") { "\"${100 + it}\"" }
        val screens = listOf(DISPLAY, SIDE).take(displays).joinToString(",") { """{"id":"$it","name":"Display"}""" }
        val grant = if (control) ""","controlScope":"$CONTROL"""" else ""
        val mirror = if (!metadata) "" else
            ""","mirror":{"display":"$DISPLAY","displays":[$screens],"canControl":$control$grant,"spaces":{"revision":"$REVISION","current":"${100 + current}","ids":[$ids]}}"""
        val served = if (dock) ""","macDock":1""" else ""
        val json = """{"active":{"desktop":{}},"scopedWindow":true$served,"windows":[],"viewerModes":{"generation":"$GENERATION","offered":["mirror","windows"],"active":"mirror"$mirror}}"""
        return WindowList.parse(json.toByteArray())!!
    }

    /**
     * The view as MainActivity drives it for [list]: the picture admitted, the Mirror metadata (if any) and its
     * grant. Everything it would send to the Mac, pointer and keyboard alike, lands in [sent].
     */
    private fun session(list: WindowList, inputEnabled: Boolean = false): StreamView =
        StreamView(NamedStrings(activity), { sent.add(it) }, {}, {}, {}, {}).apply {
            activity.setContentView(this)
            onMirrorScaleChange = { saved.add(it) }
            onMirrorInput = { sent.addAll(it); true }
            onMirrorDisplay = { displayPicks.add(it) }
            onMirrorSpace = { _, space -> spacePicks.add(space) }
            onMirrorWorkspace = { _, _, space -> spacePicks.add(space) }
            layOut()
            onWindowFeature(null)
            setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS)), false)
            onHostList(list, 1)
            setViewerMirror(list.viewerModes!!.mirrorPictureScope, gallery = false, presented = true)
            setMirrorControls(list.viewerModes!!.mirror, pending = false, inputEnabled = inputEnabled)
            setVideoSize(1920, 1080)
            relayOut()
        }

    /** A new list from the Mac, as MainActivity hands it on. */
    private fun StreamView.refresh(list: WindowList, inputEnabled: Boolean = false) {
        onHostList(list, 1)
        setMirrorControls(list.viewerModes!!.mirror, pending = false, inputEnabled = inputEnabled)
        relayOut()
    }

    private fun StreamView.relayOut() {
        requestLayout()
        layOut()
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

    /** A finger down and up at a point of this view, dispatched from its top as the system does. */
    private fun StreamView.tapAt(x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(now, now + 40, MotionEvent.ACTION_UP, x, y, 0)
        dispatchTouchEvent(down)
        dispatchTouchEvent(up)
        down.recycle()
        up.recycle()
        idle(50)
        relayOut()
    }

    /** The box of a shown descendant in this view's coordinates. */
    private fun StreamView.boxOf(target: View): Rect {
        val box = Rect()
        target.getDrawingRect(box)
        offsetDescendantRectToMyCoords(target, box)
        return box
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

    private fun StreamView.assertNoGlassDock() {
        assertEquals(View.GONE, dock().visibility)
        assertEquals(View.GONE, grip().visibility)
        assertFalse("the bar is not a hit target", dock().isShown)
        assertFalse("the grip is not a hit target", grip().isShown)
    }

    private fun pointerActions() = sent.mapNotNull { (it["pointer"] as? Map<*, *>)?.get("_0") as? String }

    /** One finger down, [steps] moves of [dy] each, and up, at a point of the picture, as the system dispatches it. */
    private fun StreamView.gestureAt(x: Float, y: Float, steps: Int = 0, dy: Float = 0f) {
        val start = SystemClock.uptimeMillis()
        var at = y
        fun send(action: Int) {
            val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, x, at, 0)
            dispatchTouchEvent(event)
            event.recycle()
        }
        send(MotionEvent.ACTION_DOWN)
        repeat(steps) {
            idle(16)
            at += dy
            send(MotionEvent.ACTION_MOVE)
        }
        idle(40)
        send(MotionEvent.ACTION_UP)
        idle(600)
        relayOut()
    }

    @Test fun fullScreenAndFullWindowLeaveNoDockGripOrHitArea() {
        val withDesktops = mirror(desktops = true)
        withDesktops.assertNoGlassDock()
        assertFalse("Display does not claim a dock that is not drawn", withDesktops.desktopButton().isEnabled)
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, 187f, 700f, 0)
        assertTrue(withDesktops.dispatchTouchEvent(down))
        down.recycle()
        withDesktops.layOut()
        withDesktops.assertNoGlassDock()
        mirror(desktops = false).assertNoGlassDock()
    }

    @Test fun anOlderMirrorOfferLeavesNoDockAndTheToolbarKeyboardFollowsTheGrant() {
        val stream = session(offer(metadata = false))
        stream.assertNoGlassDock()
        assertFalse(stream.toolbarButton("viewer_mirror_show_keyboard").isEnabled)
        stream.gestureAt(187f, 400f)
        assertTrue("with no grant a tap on the picture sends nothing", sent.isEmpty())
    }

    @Test fun aFullScreenPictureTapIsNotTakenByADock() {
        val stream = session(offer(control = true), inputEnabled = true)
        stream.assertNoGlassDock()
        stream.gestureAt(187f, 260f)
        stream.assertNoGlassDock()
        assertEquals("a picture tap still reaches the Mac", 1, pointerActions().count { it == "leftDown" })
    }

    @Test fun theToolbarKeyboardStillWorksWithoutTheGlassDock() {
        val stream = session(offer(control = true), inputEnabled = true)
        controller.windowFocusChanged(true)
        org.robolectric.util.ReflectionHelpers.callInstanceMethod<Any>(stream.rootView.parent, "dispatchAppVisibility",
            org.robolectric.util.ReflectionHelpers.ClassParameter.from(Boolean::class.javaPrimitiveType, true))
        idle(100)
        stream.relayOut()
        stream.assertNoGlassDock()
        stream.tap(stream.toolbarButton("viewer_mirror_show_keyboard"))
        idle(50)
        val imm = shadowOf(activity.getSystemService(InputMethodManager::class.java))
        assertTrue("the toolbar keyboard still opens", imm.isSoftInputVisible)
        stream.assertNoGlassDock()
        stream.tap(stream.toolbarButton("viewer_mirror_hide_keyboard"))
        assertFalse("the toolbar keyboard still closes", imm.isSoftInputVisible)
    }

    private companion object {
        const val DOCK_OFFER = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
        const val APP_RUNNING = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
        const val APP_CLOSED = "3c4d5e6f-7081-4c9d-aebf-2a3b4c5d6e7f"
        const val GENERATION = "00000000-0000-4000-8000-000000000001"
        const val DISPLAY = "00000000-0000-4000-8000-000000000002"
        const val REVISION = "00000000-0000-4000-8000-000000000003"
        const val SIDE = "00000000-0000-4000-8000-000000000004"
        const val CONTROL = "00000000-0000-4000-8000-000000000005"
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
