package sill.android

import android.app.Activity
import android.app.Application
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.MotionEvent.*
import android.view.View
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.PointerAction
import sill.protocol.ScrollPhase
import sill.protocol.WindowList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w900dp-h600dp-mdpi")
class StylusPalmRejectionTest {
    @Test
    fun stylusTapIgnoresPalmPinchAndTailAndFreshFingersStillWork() = viewer {
        val pen = Contact(7, TOOL_TYPE_STYLUS, 450f, 300f)
        val palm = Contact(3, TOOL_TYPE_FINGER, 530f, 300f)
        send(ACTION_DOWN, pen)
        send(pointerDown(1), pen, palm)
        send(ACTION_MOVE, pen, palm.copy(x = 750f))
        send(pointerUp(0), pen, palm)
        send(ACTION_MOVE, palm.copy(y = 400f))
        send(ACTION_UP, palm)
        assertEquals(tapActions, actions())
        assertEquals(0.5, tapX(), 0.001)

        messages.clear()
        send(ACTION_DOWN, palm)
        send(ACTION_MOVE, palm.copy(y = 390f))
        send(ACTION_CANCEL, palm.copy(y = 390f))
        assertEquals(listOf(ScrollPhase.BEGAN.wire, ScrollPhase.ENDED.wire), phases())
        assertTrue(messages.any { it.containsKey("scroll") })

        messages.clear()
        send(ACTION_DOWN, palm)
        send(ACTION_UP, palm)
        assertEquals(tapActions, actions())
        val beforePinch = tapX()

        messages.clear()
        val otherFinger = Contact(4, TOOL_TYPE_FINGER, 370f, 300f)
        send(ACTION_DOWN, palm)
        send(pointerDown(1), palm, otherFinger)
        send(ACTION_MOVE, palm.copy(x = 620f), otherFinger.copy(x = 280f))
        send(pointerUp(1), palm.copy(x = 620f), otherFinger.copy(x = 280f))
        send(ACTION_UP, palm.copy(x = 620f))
        assertTrue(messages.isEmpty())
        layout()
        send(ACTION_DOWN, palm)
        send(ACTION_UP, palm)
        val afterPinch = tapX()
        assertTrue("Pinch should move normalized x from $beforePinch toward center, but got $afterPinch",
            afterPinch > 0.5 && afterPinch < beforePinch)
    }

    @Test
    fun penArrivalClosesFingerScrollAndRoutesOnlyPenMovement() = viewer {
        val finger = Contact(2, TOOL_TYPE_FINGER, 405f, 260f)
        val moved = finger.copy(y = 330f)
        val pen = Contact(9, TOOL_TYPE_STYLUS, 470f, 350f)
        send(ACTION_DOWN, finger)
        send(ACTION_MOVE, moved)
        send(pointerDown(1), moved, pen)
        send(ACTION_MOVE, moved.copy(y = 425f), pen.copy(y = 290f))
        send(ACTION_CANCEL, moved, pen.copy(y = 290f))
        assertEquals(List(2) { listOf(ScrollPhase.BEGAN.wire, ScrollPhase.ENDED.wire) }.flatten(), phases())
        val deltas = messages.mapNotNull { (it["scroll"] as? Map<*, *>)?.get("dy") as? Double }
        assertEquals(2, deltas.size)
        assertTrue(deltas.first() > 0 && deltas.last() < 0)
        assertTrue(actions().isEmpty())

        messages.clear()
        send(ACTION_DOWN, finger)
        send(ACTION_UP, finger)
        assertEquals(tapActions, actions())
    }

    private data class Contact(val id: Int, val tool: Int, val x: Float, val y: Float)

    private class Viewer(val view: StreamView, val messages: MutableList<Map<String, Any?>>) {
        private var time = SystemClock.uptimeMillis()
        private var downTime = time
        val tapActions = listOf(PointerAction.MOVE.wire, PointerAction.LEFT_DOWN.wire, PointerAction.LEFT_UP.wire)

        fun actions() = messages.mapNotNull { (it["pointer"] as? Map<*, *>)?.get("_0") }
        fun phases() = messages.mapNotNull { (it["scrollGesture"] as? Map<*, *>)?.get("_0") }
        fun tapX() = (messages.first { it.containsKey("pointer") }["pointer"] as Map<*, *>)["x"] as Double

        fun pointerDown(index: Int) = ACTION_POINTER_DOWN or (index shl ACTION_POINTER_INDEX_SHIFT)
        fun pointerUp(index: Int) = ACTION_POINTER_UP or (index shl ACTION_POINTER_INDEX_SHIFT)

        fun layout() {
            view.measure(View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY))
            view.layout(0, 0, 900, 600)
            shadowOf(Looper.getMainLooper()).idle()
        }

        fun send(action: Int, vararg contacts: Contact) {
            time += 16
            if (action == ACTION_DOWN) downTime = time
            val properties = contacts.map { contact ->
                MotionEvent.PointerProperties().apply { id = contact.id; toolType = contact.tool }
            }.toTypedArray()
            val coordinates = contacts.map { contact ->
                MotionEvent.PointerCoords().apply { x = contact.x; y = contact.y; pressure = 1f }
            }.toTypedArray()
            val event = MotionEvent.obtain(downTime, time, action, contacts.size, properties, coordinates,
                0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
            try {
                assertTrue(view.dispatchTouchEvent(event))
            } finally {
                event.recycle()
            }
        }
    }

    private fun viewer(test: Viewer.() -> Unit) {
        Robolectric.buildActivity(Activity::class.java).setup().use { controller ->
            val activity = controller.get()
            val messages = mutableListOf<Map<String, Any?>>()
            val view = StreamView(activity, send = messages::add, onWindows = {}, onDisconnect = {}, onMenus = {}, onPaste = {})
            activity.setContentView(view)
            val list = WindowList.parse("""
                {"active":{"window":{"_0":7}},"windows":[
                  {"id":7,"title":"Fixture","appName":"Fixture","bundleID":"fixture","width":900,"height":600}
                ]}
            """.trimIndent().encodeToByteArray())
            view.onHostList(checkNotNull(list), 1)
            val viewer = Viewer(view, messages)
            viewer.layout()
            messages.clear()
            viewer.test()
        }
    }
}
