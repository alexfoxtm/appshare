package expo.modules.t3terminal

import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class TerminalNativeInputViewTest {
  @Test
  fun lateImeCallbacksCannotMutateOrSendIntoTheResumedEditor() {
    val text = mutableListOf<String>()
    val deletes = mutableListOf<Int>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onText = { text += it }
      onDelete = { deletes += it }
      enabledForInput = true
    }
    val stale = checkNotNull(view.onCreateInputConnection(EditorInfo()))
    assertTrue(stale.setComposingText("retired", 1))
    view.enabledForInput = false
    view.enabledForInput = true
    val current = checkNotNull(view.onCreateInputConnection(EditorInfo()))
    assertTrue(current.commitText("first", 1))
    assertTrue(current.setComposingText("fresh", 1))

    assertFalse(stale.setComposingText("late", 1))
    assertFalse(stale.finishComposingText())
    assertFalse(stale.commitText("late", 1))
    assertFalse(stale.commitText("late API 33+", 1, null))
    assertFalse(stale.deleteSurroundingText(1, 0))
    assertFalse(stale.deleteSurroundingTextInCodePoints(1, 0))
    assertFalse(stale.performEditorAction(EditorInfo.IME_ACTION_SEND))
    assertFalse(stale.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)))
    stale.closeConnection()
    assertEquals(listOf("first"), text)
    assertTrue(deletes.isEmpty())

    assertTrue(current.performEditorAction(EditorInfo.IME_ACTION_SEND))
    assertEquals(listOf("first", "fresh", "\r"), text)
    assertTrue(current.deleteSurroundingText(1, 0))
    assertEquals(listOf(1), deletes)
  }

  @Test
  fun aReplacementConnectionRetiresTheOldOneWithoutALifecycleChange() {
    val text = mutableListOf<String>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onText = { text += it }
      enabledForInput = true
    }
    val old = checkNotNull(view.onCreateInputConnection(EditorInfo()))
    assertTrue(old.setComposingText("old", 1))
    val replacement = checkNotNull(view.onCreateInputConnection(EditorInfo()))
    assertFalse(old.performEditorAction(EditorInfo.IME_ACTION_SEND))
    assertTrue(replacement.commitText("replacement", 1))
    assertEquals(listOf("replacement"), text)
  }
}
