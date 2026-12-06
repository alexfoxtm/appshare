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
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.TextView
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
import sill.protocol.MacDock
import sill.protocol.WindowList
import java.util.concurrent.TimeUnit

/**
 * The Full Screen Mirror toolbar and Dock in a real [StreamView]: the toolbar's Fill/Fit button switches Fill to
 * Fit and back, and each choice is saved; the Dock hides 3 s after the toolbar opens it, with no other event, and
 * the idle handle fades; one display with no Spaces still has a Dock with its shortcuts, and the toolbar opens it;
 * a tap on the toolbar while the Dock is shown hides it, and the toolbar's action runs in the same tap. An older
 * Mac's view-only Mirror offer, with no display metadata, still has a Dock; a tap on the trackpad hides the Dock and
 * sends nothing to the Mac; only a finger on the Dock restarts its 3 s, not its own scroll to the current desktop;
 * while a mode change is pending, the Display control opens and closes the Dock, and its tiles keep their guards.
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

    private fun StreamView.openWithGrip() {
        grip().performClick()
        relayOut()
        assertEquals("the handle opens the Dock", View.VISIBLE, dock().visibility)
    }

    private fun StreamView.dockTags() = dock().descendants.mapNotNull { it.tag as? String }.toList()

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
    @Test fun anOlderMacsViewOnlyMirrorOfferStillHasADockAndControlStillFollowsItsGrants() {
        // An older Mac's view-only Mirror offer: an active scoped desktop and a mode generation, no nested metadata.
        val stream = session(offer(metadata = false))
        assertEquals("the picture is admitted, in Fill", PictureScale.FILL, stream.mirrorScale)
        assertTrue("the handle shows", stream.grip().visibility == View.VISIBLE)
        val desktop = stream.desktopButton()
        assertTrue("the toolbar's Display control is enabled", desktop.isEnabled)
        stream.tap(desktop)
        assertEquals("Display opens the Dock", View.VISIBLE, stream.dock().visibility)
        assertEquals("no tiles, the toolbar's actions", listOf("shortcut:scale", "shortcut:keyboard", "shortcut:settings"),
            stream.dockTags())
        val shortcuts = stream.dock().descendants.filter { (it.tag as? String)?.startsWith("shortcut:") == true }
            .associate { it.tag as String to it.isEnabled }
        assertEquals("Fill/Fit and Settings act; the keyboard follows the control grant, and there is none",
            mapOf("shortcut:scale" to true, "shortcut:keyboard" to false, "shortcut:settings" to true), shortcuts)
        assertFalse("the toolbar's keyboard follows the grant too",
            stream.toolbarButton("viewer_mirror_show_keyboard").isEnabled)
        stream.dock().descendants.single { it.tag == "shortcut:scale" }.performClick()
        assertEquals("the Dock's Fill/Fit works", PictureScale.FIT, stream.mirrorScale)
        stream.tap(stream.desktopButton())
        assertEquals("Display closes it again", View.GONE, stream.dock().visibility)
        stream.tapAt(187f, 400f)
        assertTrue("with no grant a tap on the picture sends nothing to the Mac", sent.isEmpty())
    }

    @Test fun aTapOnTheTrackpadHidesTheDockAndSendsNothingToTheMac() {
        val stream = session(offer(control = true), inputEnabled = true)
        stream.trackpadMode = true
        stream.relayOut()
        val pad = stream.descendants.filterIsInstance<TextView>().single { it.isShown && it.text.startsWith("Trackpad") }
        val box = stream.boxOf(pad)
        stream.openWithGrip()
        assertTrue("the trackpad is outside the Dock", !Rect.intersects(box, stream.boxOf(stream.dock())))
        stream.tapAt(box.exactCenterX(), box.exactCenterY())
        assertEquals("a tap on the trackpad hides the Dock", View.GONE, stream.dock().visibility)
        assertTrue("and sends nothing to the Mac: $sent", sent.isEmpty())
        stream.openWithGrip()
        stream.tap(stream.scaleButton())
        assertEquals("a toolbar button still hides it", View.GONE, stream.dock().visibility)
        assertEquals("and still acts in the same tap", PictureScale.FIT, stream.mirrorScale)
        assertTrue(sent.isEmpty())
        stream.tapAt(box.exactCenterX(), box.exactCenterY())
        assertTrue("with the Dock hidden the same tap on the trackpad reaches the Mac", sent.isNotEmpty())
    }

    @Test fun aSpaceChangedOnTheMacScrollsItsTileIntoViewAndTheDockStillHidesThreeSecondsAfterTheLastTouch() {
        val stream = session(offer(desktops = 16, current = 1, control = true), inputEnabled = true)
        stream.openWithGrip()
        idle(1_800)
        stream.refresh(offer(desktops = 16, current = 16, control = true), inputEnabled = true)
        idle(50)
        stream.relayOut()
        val scroll = stream.dock().descendants.filterIsInstance<HorizontalScrollView>().single()
        val tile = stream.dock().descendants.single { it.tag == "desktop:$DISPLAY:116" }
        val left = scroll.getChildAt(0).left + tile.left
        assertTrue("the tiles do not fit, so the Dock scrolls", scroll.getChildAt(0).width > scroll.width && scroll.width > 0)
        assertTrue("desktop 16 at $left..${left + tile.width} is scrolled into view at ${scroll.scrollX}..${scroll.scrollX + scroll.width}",
            left >= scroll.scrollX && left + tile.width <= scroll.scrollX + scroll.width)
        assertEquals("still up 1.85 s after the last touch", View.VISIBLE, stream.dock().visibility)
        idle(1_250)
        assertEquals("the Dock's own scroll is no touch: hidden 3 s after the handle opened it", View.GONE,
            stream.dock().visibility)
    }

    @Test fun aFingerScrollOnTheDockStillRestartsItsThreeSeconds() {
        val stream = session(offer(desktops = 16, current = 1, control = true), inputEnabled = true)
        stream.openWithGrip()
        idle(2_000)
        val box = stream.boxOf(stream.dock())
        val y = box.exactCenterY()
        var x = box.exactCenterX()
        val start = SystemClock.uptimeMillis()
        fun send(action: Int) {
            val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, x, y, 0)
            stream.dispatchTouchEvent(event)
            event.recycle()
        }
        send(MotionEvent.ACTION_DOWN)
        repeat(5) {
            idle(20)
            x -= 30f
            send(MotionEvent.ACTION_MOVE)
        }
        idle(20)
        send(MotionEvent.ACTION_UP)
        stream.relayOut()
        assertTrue("the finger scrolled the Dock", stream.dock().descendants.filterIsInstance<HorizontalScrollView>().single().scrollX > 0)
        idle(1_750)
        assertEquals("a finger scroll on the Dock restarts its 3 s: still up 3.9 s after opening", View.VISIBLE,
            stream.dock().visibility)
        idle(1_500)
        assertEquals("and it hides 3 s after that touch", View.GONE, stream.dock().visibility)
    }

    @Test fun whileAModeChangeIsPendingTheDisplayControlOpensAndClosesTheDockAndItsTilesKeepTheirGuards() {
        val list = offer(desktops = 3, current = 2, displays = 2, control = true)
        val stream = session(list, inputEnabled = true)
        // Windows picked, the Mac not answered yet: the old picture and the handle are still there.
        stream.setViewerModePresentation(ViewerModeChoices(ViewerMode.MIRROR, setOf(ViewerMode.MIRROR, ViewerMode.WINDOWS),
            ViewerMode.WINDOWS), false)
        stream.setMirrorControls(list.viewerModes!!.mirror, pending = true, inputEnabled = false)
        stream.relayOut()
        stream.openWithGrip()
        val display = stream.desktopButton()
        assertTrue("Display is shown and enabled", display.isShown && display.isEnabled)
        stream.tap(display)
        assertEquals("Display closes the Dock it shows as enabled", View.GONE, stream.dock().visibility)
        stream.tap(stream.desktopButton())
        assertEquals("and opens it from the toolbar", View.VISIBLE, stream.dock().visibility)
        val tiles = stream.dock().descendants.filter { (it.tag as? String)?.let { tag -> tag.startsWith("display:") || tag.startsWith("desktop:") } == true }.toList()
        assertEquals("two displays and three desktops", 5, tiles.size)
        assertTrue("no display or desktop tile can act while the change is pending", tiles.none { it.isEnabled })
        tiles.forEach { it.performClick() }
        assertTrue("no display pick reached the Mac", displayPicks.isEmpty())
        assertTrue("no desktop pick reached the Mac", spacePicks.isEmpty())
        assertEquals("an inert tile leaves the Dock up", View.VISIBLE, stream.dock().visibility)
        stream.tap(stream.desktopButton())
        assertEquals("Display closes it again", View.GONE, stream.dock().visibility)
    }

    // MARK: The Mac's Dock (kind 218) and the first picture tap (owner, 2026-12-06)

    private val dockCatalog = MacDock.Catalog(DOCK_OFFER, listOf(
        MacDock.App(APP_RUNNING, "Notes", true, null), MacDock.App(APP_CLOSED, "Calendar", false, null)), MacDock.LIVE_ORDER, null)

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

    @Test fun aMirrorPictureTapWithTheDockOpenHidesItAndReachesTheMacOnceAsWithTheDockHidden() {
        val stream = session(offer(control = true), inputEnabled = true)
        stream.gestureAt(187f, 260f)
        val hidden = pointerActions()
        assertEquals("with the Dock hidden a tap on the picture is one click", 1, hidden.count { it == "leftDown" })
        sent.clear()
        stream.openWithGrip()
        assertTrue("the tap point is outside the Dock", !stream.boxOf(stream.dock()).contains(187, 260))
        stream.gestureAt(187f, 260f)
        assertEquals("the tap hides the Dock", View.GONE, stream.dock().visibility)
        assertEquals("and reaches the Mac once, exactly as with the Dock hidden", hidden, pointerActions())
    }

    @Test fun aDragOnTheMirrorPictureWithTheDockOpenIsTheSameDragNotAClick() {
        val stream = session(offer(control = true), inputEnabled = true)
        stream.gestureAt(187f, 200f, steps = 8, dy = 12f)
        val hidden = pointerActions()
        sent.clear()
        stream.openWithGrip()
        stream.gestureAt(187f, 200f, steps = 8, dy = 12f)
        assertEquals(View.GONE, stream.dock().visibility)
        assertEquals("the same gesture as with the Dock hidden, no extra click", hidden, pointerActions())
    }

    @Test fun withoutAControlGrantAMirrorPictureTapWithTheDockOpenOnlyHidesIt() {
        val stream = session(offer(control = false))
        stream.openWithGrip()
        stream.gestureAt(187f, 260f)
        assertEquals(View.GONE, stream.dock().visibility)
        assertTrue("nothing reaches the Mac without its grant: $sent", sent.isEmpty())
    }

    @Test fun aMacThatServesItsDockOpensOnItsAppsAndATapOpensThatApp() {
        val opened = mutableListOf<Triple<String, String, Boolean>>()
        var requests = 0
        val stream = session(offer(control = true, dock = true), inputEnabled = true)
        stream.onMacDockRequest = { requests++ }
        stream.onMacDockOpen = { offer, id, windows -> opened.add(Triple(offer, id, windows)); true }
        stream.setMacDock(dockCatalog, emptyMap())
        stream.relayOut()
        stream.openWithGrip()
        assertEquals("each opening asks the Mac for its Dock", 1, requests)
        assertEquals("the Mac's apps in its order, then Display and the toolbar's actions",
            listOf("app:$APP_RUNNING", "app:$APP_CLOSED", "shortcut:page", "shortcut:scale", "shortcut:keyboard", "shortcut:settings"),
            stream.dockTags().filter { it.startsWith("app:") || it.startsWith("shortcut:") })
        stream.dock().descendants.single { it.tag == "app:$APP_CLOSED" }.performClick()
        assertEquals("a pinned closed app opens by its own catalog id, in Mirror", listOf(Triple(DOCK_OFFER, APP_CLOSED, false)), opened)
        assertEquals("the pick hides the Dock", View.GONE, stream.dock().visibility)
        assertTrue("an app tap sends no click to the Mac: $sent", pointerActions().isEmpty())
    }

    @Test fun displayTurnsToTheDesktopsAndAppsBack() {
        val stream = session(offer(control = true, dock = true), inputEnabled = true)
        stream.setMacDock(dockCatalog, emptyMap())
        stream.relayOut()
        stream.openWithGrip()
        stream.dock().descendants.single { it.tag == "shortcut:page" }.performClick()
        stream.relayOut()
        assertEquals("Display shows the desktops", listOf("desktop:$DISPLAY:101", "desktop:$DISPLAY:102", "desktop:$DISPLAY:103"),
            stream.dockTags().filter { it.startsWith("desktop:") })
        assertTrue("and no apps", stream.dockTags().none { it.startsWith("app:") })
        stream.dock().descendants.single { it.tag == "shortcut:page" }.performClick()
        stream.relayOut()
        assertTrue("Apps comes back", stream.dockTags().contains("app:$APP_RUNNING"))
        assertEquals(View.VISIBLE, stream.dock().visibility)
    }

    @Test fun withoutControlTheDockAppsAreInert() {
        val opened = mutableListOf<String>()
        val stream = session(offer(control = false, dock = true))
        stream.onMacDockOpen = { _, id, _ -> opened.add(id); true }
        stream.setMacDock(dockCatalog, emptyMap())
        stream.relayOut()
        stream.openWithGrip()
        val tile = stream.dock().descendants.single { it.tag == "app:$APP_RUNNING" }
        assertFalse(tile.isEnabled)
        tile.performClick()
        assertTrue(opened.isEmpty())
    }

    @Test fun theDocksAndTheToolbarsKeyboardOpenTheKeyboardOnTheFirstTapAndTheHidingDockLeavesItUp() {
        val stream = session(offer(control = true), inputEnabled = true)
        // The window has focus, as on the device: the keyboard opens only into a focused window.
        controller.windowFocusChanged(true)
        // Robolectric leaves its window hidden to views until the app visibility the system would dispatch.
        org.robolectric.util.ReflectionHelpers.callInstanceMethod<Any>(stream.rootView.parent, "dispatchAppVisibility",
            org.robolectric.util.ReflectionHelpers.ClassParameter.from(Boolean::class.javaPrimitiveType, true))
        idle(100)
        stream.relayOut()
        assertTrue(stream.hasWindowFocus())
        assertEquals(View.VISIBLE, stream.windowVisibility)
        stream.openWithGrip()
        stream.tap(stream.dock().descendants.single { it.tag == "shortcut:keyboard" })
        idle(50)
        val imm = shadowOf(activity.getSystemService(InputMethodManager::class.java))
        assertEquals("the pick hides the Dock", View.GONE, stream.dock().visibility)
        assertNotNull("and the toolbar shows it as up", stream.toolbarButton("viewer_mirror_hide_keyboard"))
        assertTrue("one tap shows the keyboard", imm.isSoftInputVisible)
        idle(3_500)
        stream.relayOut()
        assertTrue("the Dock gone, the keyboard stays", imm.isSoftInputVisible)
        stream.tap(stream.toolbarButton("viewer_mirror_hide_keyboard"))
        assertFalse("the toolbar's keyboard hides it", imm.isSoftInputVisible)
        stream.openWithGrip()
        stream.tap(stream.toolbarButton("viewer_mirror_show_keyboard"))
        idle(50)
        assertEquals("with the Dock open, the toolbar's keyboard hides the Dock", View.GONE, stream.dock().visibility)
        assertTrue("and shows the keyboard in the same tap", imm.isSoftInputVisible)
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
