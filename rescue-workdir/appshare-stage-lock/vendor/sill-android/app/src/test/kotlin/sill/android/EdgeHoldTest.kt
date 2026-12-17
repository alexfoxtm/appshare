package sill.android

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.Source
import sill.protocol.WindowInfo
import sill.protocol.WindowList
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class EdgeHoldTest {
    private val stage = EdgeHold.Stage(1000f, 600f, 36f)
    private val strip = EdgeHold.Context(true, listOf(1L, 2L, 3L), 2L)

    private fun list(active: Source = Source.Window(2), switch: String? = "00000000-0000-4000-8000-000000000001",
                     scoped: Boolean = true, locked: Boolean? = null) = WindowList("Fixture", listOf(
        WindowInfo(3, "Third", "Notes", "com.apple.Notes", 100, 100),
        WindowInfo(1, "First", "Notes", "com.apple.Notes", 100, 100),
        WindowInfo(2, "Second", "Notes", "com.apple.Notes", 100, 100),
    ), active, "fixture", null, null, null, null, scopedWindow = scoped, scopedWindowSwitch = switch,
        locked = locked)

    @Test fun edgesStepAlongTheStripWithoutWrapping() {
        assertEquals(1L, EdgeHold.decide(10f, 300f, stage, strip))
        assertEquals(3L, EdgeHold.decide(990f, 300f, stage, strip))
        assertNull(EdgeHold.decide(500f, 300f, stage, strip))
        assertNull(EdgeHold.decide(10f, 300f, stage, strip.copy(selected = 1L)))
        assertNull(EdgeHold.decide(990f, 300f, stage, strip.copy(selected = 3L)))
        assertNull(EdgeHold.decide(10f, 300f, stage, EdgeHold.Context.NONE))
        assertNull(EdgeHold.decide(-1f, 300f, stage, strip))
        assertNull(EdgeHold.decide(10f, 300f, stage.copy(width = 60f), strip))
    }

    @Test fun contextFollowsTheScopedTabStrip() {
        assertEquals(EdgeHold.Context(true, listOf(1L, 2L, 3L), 2L), EdgeHold.context(list(), canSwitch = true))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(list(), canSwitch = false))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(list(switch = null), canSwitch = true))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(list(scoped = false), canSwitch = true))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(list(locked = true), canSwitch = true))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(list(active = Source.Desktop), canSwitch = true))
        assertEquals(EdgeHold.Context.NONE, EdgeHold.context(null, canSwitch = true))
    }

    @Test fun holdThenLiftAsksForTheNeighbourAndOwnsTheLift() {
        val finger = EdgeHoldFinger()
        assertTrue(finger.down(990f, 300f, stage, strip))
        assertFalse(finger.swallows)
        assertEquals(3L, finger.fire(stage, strip))
        assertTrue(finger.swallows)
        finger.moved(700f, 300f, 8f)
        assertTrue(finger.swallows)
        assertEquals(3L, finger.lift(strip))
        assertFalse(finger.swallows)
        assertNull(finger.lift(strip))
    }

    @Test fun movingOrASecondFingerBeforeTheHoldLeavesThePicture() {
        val finger = EdgeHoldFinger()
        assertTrue(finger.down(10f, 300f, stage, strip))
        finger.moved(30f, 300f, 8f)
        assertFalse(finger.armed)
        assertNull(finger.fire(stage, strip))
        assertFalse(finger.swallows)

        assertTrue(finger.down(10f, 300f, stage, strip))
        finger.extraFinger()
        assertNull(finger.fire(stage, strip))
        assertFalse(finger.swallows)
    }

    @Test fun aSecondFingerAfterTheHoldStillOwnsTheGestureButAsksForNothing() {
        val finger = EdgeHoldFinger()
        finger.down(10f, 300f, stage, strip)
        assertEquals(1L, finger.fire(stage, strip))
        finger.extraFinger()
        assertTrue(finger.swallows)
        assertNull(finger.lift(strip))
        assertFalse(finger.swallows)
    }

    @Test fun aStripThatChangedUnderTheFingerAsksForNothing() {
        val finger = EdgeHoldFinger()
        assertFalse(finger.down(500f, 300f, stage, strip))
        assertNull(finger.fire(stage, strip))

        finger.down(990f, 300f, stage, strip)
        assertNull(finger.fire(stage, EdgeHold.Context.NONE))
        assertFalse(finger.swallows)

        finger.down(990f, 300f, stage, strip)
        assertEquals(3L, finger.fire(stage, strip))
        assertNull(finger.lift(strip.copy(selected = 3L)))

        finger.down(990f, 300f, stage, strip)
        finger.fire(stage, strip)
        assertNull(finger.lift(EdgeHold.Context.NONE))
    }

    /** A real [StreamView] in window mode on window 1 of three, the tab strip showing 1, 2, 3 in that order. */
    private class Stream {
        val activity: Activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val switches = mutableListOf<Long>()
        val view = StreamView(activity, {}, {}, {}, {}, {}).apply {
            activity.setContentView(this)
            windowPickerOffered = true
            onSwitchWindow = { _, id -> switches.add(id); true }
            layOut()
            onWindowFeature(null)
            onHostList(WindowList("Fixture", listOf(
                WindowInfo(3, "Third", "Notes", "com.apple.Notes", 100, 100),
                WindowInfo(1, "First", "Notes", "com.apple.Notes", 100, 100),
                WindowInfo(2, "Second", "Notes", "com.apple.Notes", 100, 100),
            ), Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
                scopedWindowSwitch = "00000000-0000-4000-8000-000000000001"), 1)
            layOut()
        }
        private val downTime = SystemClock.uptimeMillis()
        private var at = downTime

        fun StreamView.layOut() {
            measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
            layout(0, 0, 375, 720)
        }

        /**
         * Opens the session pill's switcher, the glass panel that holds the window tab strip. A finger on the picture
         * tucks the pill, so the controls come back first. These are clicks, not touches: no pointer reaches the view.
         */
        fun openSwitcher() {
            shown("Show Controls")?.performClick()
            view.layOut()
            idle(50)
            shown("Switcher")!!.performClick()
            view.layOut()
            idle(50)
            view.layOut()
        }

        private fun shown(label: String) = view.descendants.singleOrNull { it.isShown && it.contentDescription?.toString() == label }

        /** The centre of the shown tab for [title], in the view's coordinates. */
        fun tab(title: String): Pair<Float, Float> {
            val tile = view.descendants.single { it.isShown && it.isClickable && it.contentDescription?.toString() == title }
            val box = Rect()
            tile.getDrawingRect(box)
            view.offsetDescendantRectToMyCoords(tile, box)
            return box.exactCenterX() to box.exactCenterY()
        }

        /** One event from the top of the view, as the system sends it: [fingers] are (pointer id, x, y). */
        fun send(action: Int, index: Int, vararg fingers: Triple<Int, Float, Float>) {
            at += 20
            val properties = fingers.map { (id, _, _) ->
                MotionEvent.PointerProperties().apply { this.id = id; toolType = MotionEvent.TOOL_TYPE_FINGER }
            }.toTypedArray()
            val coords = fingers.map { (_, x, y) -> MotionEvent.PointerCoords().apply { this.x = x; this.y = y; pressure = 1f; size = 1f } }
                .toTypedArray()
            val event = MotionEvent.obtain(downTime, at, action or (index shl MotionEvent.ACTION_POINTER_INDEX_SHIFT),
                fingers.size, properties, coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
            view.dispatchTouchEvent(event)
            event.recycle()
            idle(10)
        }

        fun idle(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)

        /** One finger held still on the right edge past the long press. */
        fun holdRightEdge(): Triple<Int, Float, Float> {
            val edge = Triple(0, 370f, 420f)
            send(MotionEvent.ACTION_DOWN, 0, edge)
            idle(ViewConfiguration.getLongPressTimeout() + 100L)
            return edge
        }
    }

    @Test fun aRealStreamHoldsTheRightEdgeAndTheLiftAsksForTheRightNeighbour() {
        val stream = Stream()
        val edge = stream.holdRightEdge()
        stream.send(MotionEvent.ACTION_UP, 0, edge)
        assertEquals(listOf(2L), stream.switches)
    }

    @Test fun aSecondFingerOnTheTabStripAfterTheHoldAsksForNothing() {
        val stream = Stream()
        val edge = stream.holdRightEdge()
        // The edge finger's own down tucked the pill and closed the switcher, so the strip opens while the hold is held.
        stream.openSwitcher()
        val (tabX, tabY) = stream.tab("First")
        val onTab = Triple(1, tabX, tabY)
        // Split dispatch gives the second finger to the tab strip, so the touch layer never sees it land.
        stream.send(MotionEvent.ACTION_POINTER_DOWN, 1, edge, onTab)
        // The edge finger lifts while the tab finger stays down: the touch layer gets a plain ACTION_UP.
        stream.send(MotionEvent.ACTION_POINTER_UP, 0, edge, onTab)
        assertEquals(emptyList<Long>(), stream.switches)
        stream.send(MotionEvent.ACTION_UP, 0, onTab)
        assertEquals(emptyList<Long>(), stream.switches)
    }

    @Test fun anEdgeFingerThatLandsAfterAFingerOnTheTabStripIsNotAHold() {
        val stream = Stream()
        stream.openSwitcher()
        val (tabX, tabY) = stream.tab("First")
        val onTab = Triple(0, tabX, tabY)
        val edge = Triple(1, 370f, 420f)
        stream.send(MotionEvent.ACTION_DOWN, 0, onTab)
        stream.send(MotionEvent.ACTION_POINTER_DOWN, 1, onTab, edge)
        stream.idle(ViewConfiguration.getLongPressTimeout() + 100L)
        stream.send(MotionEvent.ACTION_POINTER_UP, 1, onTab, edge)
        stream.send(MotionEvent.ACTION_UP, 0, onTab)
        assertEquals(emptyList<Long>(), stream.switches)
    }
}
