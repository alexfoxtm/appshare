package expo.modules.t3terminal

import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class TerminalCanvasViewTest {
  private fun touch(
    view: TerminalCanvasView,
    action: Int,
    y: Float,
    downTime: Long,
    eventTime: Long,
  ) {
    val event = MotionEvent.obtain(downTime, eventTime, action, 10f, y, 0)
    try {
      view.onTouchEvent(event)
    } finally {
      event.recycle()
    }
  }

  @Test
  fun performClickRequestsKeyboardForAccessibility() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    var requests = 0
    view.onRequestKeyboard = { requests++ }

    // Accessibility services dispatch ACTION_CLICK as performClick without
    // ever passing through the gesture detector, and treat a false result as
    // an unhandled action. The keyboard request must reach the host and the
    // canvas must report that it consumed the activation.
    assertTrue(view.performClick())
    assertEquals(1, requests)
  }

  @Test
  fun aCompletedTapRequestsKeyboardExactlyOnce() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    var requests = 0
    view.onRequestKeyboard = { requests++ }

    // Touch-down is not a decision yet: only the completed tap requests the
    // keyboard, and it must do so once rather than again on top of onDown.
    val downTime = SystemClock.uptimeMillis()
    touch(view, MotionEvent.ACTION_DOWN, 10f, downTime, downTime)
    assertEquals(0, requests)
    touch(view, MotionEvent.ACTION_UP, 10f, downTime, downTime + 20)
    assertEquals(1, requests)
  }

  @Test
  fun scrollingLeavesTheKeyboardAlone() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    var requests = 0
    var rows = 0
    view.onRequestKeyboard = { requests++ }
    view.onScrollRows = { rows += it }

    val downTime = SystemClock.uptimeMillis()
    touch(view, MotionEvent.ACTION_DOWN, 10f, downTime, downTime)
    touch(view, MotionEvent.ACTION_MOVE, 400f, downTime, downTime + 20)
    touch(view, MotionEvent.ACTION_UP, 400f, downTime, downTime + 40)

    // The gesture was recognized as a scroll, not a tap: the terminal scrolled
    // and the IME was never asked to open.
    assertTrue(rows != 0)
    assertEquals(0, requests)
  }

  @Test
  fun longPressSelectionLeavesTheKeyboardAlone() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    var requests = 0
    view.onRequestKeyboard = { requests++ }

    val downTime = SystemClock.uptimeMillis()
    touch(view, MotionEvent.ACTION_DOWN, 10f, downTime, downTime)
    // The long press fires from the gesture detector's own timeout, after
    // which the lift is no longer a tap.
    shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(600))
    touch(view, MotionEvent.ACTION_UP, 10f, downTime, downTime + 600)

    assertEquals(0, requests)
  }

  @Test
  fun canvasIsClickableForAccessibility() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    assertTrue(view.isClickable)
  }
}
