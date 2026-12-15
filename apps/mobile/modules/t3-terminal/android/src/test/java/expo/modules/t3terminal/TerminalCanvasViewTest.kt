package expo.modules.t3terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class TerminalCanvasViewTest {
  @Test
  fun performClickRequestsKeyboardForAccessibility() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    var requests = 0
    view.onRequestKeyboard = { requests++ }

    // Accessibility services dispatch ACTION_CLICK as performClick without
    // ever passing through the gesture detector's onDown. View.performClick
    // returns false with no click listener; what matters is the keyboard
    // request reaching the host.
    view.performClick()
    assertEquals(1, requests)
  }

  @Test
  fun canvasIsClickableForAccessibility() {
    val view = TerminalCanvasView(RuntimeEnvironment.getApplication())
    assertTrue(view.isClickable)
  }
}
