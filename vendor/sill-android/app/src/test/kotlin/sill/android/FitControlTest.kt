package sill.android

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.widget.Button
import androidx.core.view.children
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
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

/**
 * The shared window's Fit chip with the Dock shown, in a real [StreamView]: the chip sits above the Dock, one tap
 * on it resets zoom and both pans, the chip keeps its frame for the whole tap, and the click hides the Dock.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class FitControlTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    // Sixteen windows: the Dock is as wide as the picture, so it covers the chip's column.
    private val list = WindowList("Fixture",
        (1L..16L).map { WindowInfo(it, "Window $it", "Notes", "com.apple.Notes", 100, 100) },
        Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
        scopedWindowSwitch = "00000000-0000-4000-8000-000000000001")
    private val stream = StreamView(activity, {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        windowPickerOffered = true
        layOut()
        onWindowFeature(null)
        onHostList(list, 1)
        layOut()
    }

    private fun StreamView.layOut() {
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
    }

    private fun idle(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)
    private fun dock() = stream.descendants.filterIsInstance<DockBar>().single()
    private fun grip() = stream.descendants.filterIsInstance<DockGrip>().single()
    private fun frameOf(view: View) = Rect(view.left, view.top, view.right, view.bottom)

    /** The chip is a direct child of the stream view, labelled from the toolbar's Fit string. */
    private fun fit(): Button {
        val label = activity.getString(R.string.viewer_toolbar_fit)
        val chip = stream.children.filterIsInstance<Button>().single { it.text.toString() == label }
        assertEquals(label, chip.contentDescription.toString())
        return chip
    }

    /** Zoomed to 4× and panned on both axes, with the Dock shown: the chip is lifted above the Dock. */
    private fun zoomedWithTheDock(): Button {
        stream.zoomPicture(4f, 187f, 360f, 227f, 390f)
        stream.layOut()
        val (zoom, panX, panY) = stream.zoomAndPan
        assertEquals(4f, zoom, 0f)
        assertTrue("panned on both axes: $panX, $panY", panX != 0f && panY != 0f)
        grip().performClick()
        stream.layOut()
        val chip = fit()
        assertEquals(View.VISIBLE, dock().visibility)
        assertEquals(View.VISIBLE, chip.visibility)
        assertTrue("the Dock covers the chip's column, so the chip is lifted above it",
            dock().left < chip.right && dock().right > chip.left && chip.bottom <= dock().top)
        return chip
    }

    /** A tap as a finger makes it: DOWN on the chip, [held] ms, a layout, MOVE within slop, UP. */
    private fun tap(chip: Button, held: Long) {
        val frame = frameOf(chip)
        val x = frame.exactCenterX()
        val y = frame.exactCenterY()
        val downAt = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(downAt, downAt, MotionEvent.ACTION_DOWN, x, y, 0)
        stream.dispatchTouchEvent(down)
        idle(held)
        assertEquals("the Dock stays while the finger is on Fit", View.VISIBLE, dock().visibility)
        stream.layOut()
        assertEquals("the chip keeps its frame for the whole tap", frame, frameOf(chip))
        val move = MotionEvent.obtain(downAt, SystemClock.uptimeMillis(), MotionEvent.ACTION_MOVE, x + 2f, y + 2f, 0)
        stream.dispatchTouchEvent(move)
        val up = MotionEvent.obtain(downAt, SystemClock.uptimeMillis() + 10, MotionEvent.ACTION_UP, x + 2f, y + 2f, 0)
        stream.dispatchTouchEvent(up)
        down.recycle()
        move.recycle()
        up.recycle()
        idle(50)
    }

    private fun assertAtFit(chip: Button) {
        val (zoom, panX, panY) = stream.zoomAndPan
        assertEquals(1f, zoom, 0f)
        assertEquals(0f, panX, 0f)
        assertEquals(0f, panY, 0f)
        assertEquals("the click hides the Dock", View.GONE, dock().visibility)
        stream.layOut()
        assertEquals("at its fit the chip is gone", View.GONE, chip.visibility)
    }

    @Test fun oneTapOnFitWithTheDockShownResetsZoomAndBothPans() {
        val chip = zoomedWithTheDock()
        tap(chip, held = 20)
        assertAtFit(chip)
    }

    @Test fun theDocksOwnThreeSecondsDoNotMoveTheChipUnderTheFinger() {
        val chip = zoomedWithTheDock()
        idle(DockPresence.HIDE_AFTER_MS - 100)
        stream.layOut()
        assertEquals(View.VISIBLE, dock().visibility)
        // The finger lands 100 ms before the Dock's deadline and lifts 100 ms after it.
        tap(chip, held = 200)
        assertAtFit(chip)
    }
}
