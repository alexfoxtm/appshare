package expo.modules.t3terminal

import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
  private class RecordingSelectionDelegate : TerminalSelectionDelegate {
    val words = mutableListOf<Pair<Int, Int>>()
    val extensions = mutableListOf<List<Int>>()

    override fun selectWordAt(col: Int, row: Int): Boolean {
      words += col to row
      return true
    }

    override fun extendSelection(anchorCol: Int, anchorRow: Int, col: Int, row: Int) {
      extensions += listOf(anchorCol, anchorRow, col, row)
    }

    override fun selectAll(): Boolean = false

    override fun clearSelection() {}

    override fun selectionText(): String? = null
  }

  private fun frame(cols: Int = 12, rows: Int = 6): TerminalFrame {
    val cells = cols * rows
    return TerminalFrame(
      cols = cols,
      rows = rows,
      cursorX = 0,
      cursorY = 0,
      cursorVisible = false,
      cursorStyle = 0,
      cursorBlinking = false,
      foreground = 0,
      background = 0,
      cursorColor = 0,
      cellForegrounds = IntArray(cells),
      cellBackgrounds = IntArray(cells),
      cellFlags = IntArray(cells),
      cellText = Array(cells) { "" },
    )
  }

  private fun touch(
    view: TerminalCanvasView,
    action: Int,
    y: Float,
    downTime: Long,
    eventTime: Long,
    x: Float = 10f,
  ) {
    val event = MotionEvent.obtain(downTime, eventTime, action, x, y, 0)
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
    var scrolled = 0
    view.onRequestKeyboard = { requests++ }
    view.onScrollRows = { rows, _, _ ->
      scrolled += rows
      false
    }

    val downTime = SystemClock.uptimeMillis()
    touch(view, MotionEvent.ACTION_DOWN, 10f, downTime, downTime)
    touch(view, MotionEvent.ACTION_MOVE, 400f, downTime, downTime + 20)
    touch(view, MotionEvent.ACTION_UP, 400f, downTime, downTime + 40)

    // The gesture was recognized as a scroll, not a tap: the terminal scrolled
    // and the IME was never asked to open.
    assertTrue(scrolled != 0)
    assertEquals(0, requests)
  }

  @Test
  fun aMouseWheelNotchIsOneRowAndKeepsTheTouchDirection() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    val received = mutableListOf<Int>()
    view.onScrollRows = { rows, _, _ ->
      received += rows
      false
    }
    val now = SystemClock.uptimeMillis()

    fun wheel(axis: Float) {
      val properties = arrayOf(
        MotionEvent.PointerProperties().apply {
          id = 0
          toolType = MotionEvent.TOOL_TYPE_MOUSE
        },
      )
      val coordinates = arrayOf(
        MotionEvent.PointerCoords().apply {
          x = 10f
          y = 20f
          setAxisValue(MotionEvent.AXIS_VSCROLL, axis)
        },
      )
      val event = MotionEvent.obtain(
        now, now, MotionEvent.ACTION_SCROLL, 1, properties, coordinates,
        0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_MOUSE, 0,
      )
      try {
        assertTrue(view.dispatchGenericMotionEvent(event))
      } finally {
        event.recycle()
      }
    }

    // AXIS_VSCROLL is positive for a wheel-up notch, which reaches earlier
    // content: the same sign as a downward swipe, negative rows.
    wheel(1f)
    wheel(-1f)
    assertEquals(listOf(-1, 1), received)
  }

  @Test
  fun longPressSelectsThePressedWordAndDragExtendsItWithoutTheKeyboard() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    view.setFrame(frame())
    val delegate = RecordingSelectionDelegate()
    view.selectionDelegate = delegate
    var requests = 0
    view.onRequestKeyboard = { requests++ }

    // The press lands in the middle of row 1, column 3.
    val density = view.resources.displayMetrics.density
    val x = 8f * density + view.cellWidthPx * 3.5f
    val y = 8f * density + view.cellHeightPx * 1.5f
    val downTime = SystemClock.uptimeMillis()
    touch(view, MotionEvent.ACTION_DOWN, y, downTime, downTime, x)
    // The long press fires from the gesture detector's own timeout; with a
    // delegate it starts a word selection that the held finger can drag.
    shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(600))
    assertEquals(listOf(3 to 1), delegate.words)
    assertTrue(view.hasActiveSelection())

    // Moving while held extends the same selection to the row under the finger.
    touch(view, MotionEvent.ACTION_MOVE, y + view.cellHeightPx * 2, downTime, downTime + 620, x)
    assertEquals(listOf(listOf(3, 1, 3, 3)), delegate.extensions)

    // Selection is not a tap: the lift leaves the IME alone.
    touch(view, MotionEvent.ACTION_UP, y + view.cellHeightPx * 2, downTime, downTime + 640, x)
    assertEquals(0, requests)
  }

  @Test
  fun canvasIsClickableForAccessibility() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    assertTrue(view.isClickable)
  }

  // The hint reaches TalkBack through the node the platform builds for the
  // view, so read it there rather than from the delegate that sets it.
  private fun TerminalCanvasView.hintText(): CharSequence? =
    createAccessibilityNodeInfo().hintText

  @Test
  fun nativeInputNamesTheGridAndExplainsTheKeyboard() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())

    // TalkBack hears one stop for the grid: the same name and hint VoiceOver
    // gets on iOS, not the input surface's implementation name.
    view.labelAsTerminalGrid()
    assertEquals("Terminal", view.contentDescription)
    assertEquals("Double-tap to show or hide the keyboard.", view.hintText()?.toString())

    // Leaving the native terminal leaves nothing behind.
    view.clearTerminalGridLabel()
    assertNull(view.contentDescription)
    assertNull(view.hintText())
  }
}
