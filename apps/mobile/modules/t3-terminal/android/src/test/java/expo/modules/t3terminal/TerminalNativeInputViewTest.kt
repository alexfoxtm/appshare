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
  fun imeDeletesApplyBackwardForwardAndMixedRequests() {
    val deletes = mutableListOf<Int>()
    val forwardDeletes = mutableListOf<Int>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onDelete = { deletes += it }
      onForwardDelete = { forwardDeletes += it }
      enabledForInput = true
    }
    val connection = checkNotNull(view.onCreateInputConnection(EditorInfo()))
    connection.commitText("abc", 1)

    // Backward deletes consume the text this editor sent.
    assertTrue(connection.deleteSurroundingText(1, 0))
    assertEquals(listOf(1), deletes)
    assertTrue(forwardDeletes.isEmpty())

    // A forward-only request leaves that history alone and deletes ahead.
    assertTrue(connection.deleteSurroundingText(0, 2))
    assertEquals(listOf(1), deletes)
    assertEquals(listOf(2), forwardDeletes)

    // Mixed requests do both, and code-point lengths keep their own unit.
    assertTrue(connection.deleteSurroundingTextInCodePoints(1, 3))
    assertEquals(listOf(1, 1), deletes)
    assertEquals(listOf(2, 3), forwardDeletes)

    // Forward deletes are bounded like tracked text.
    assertTrue(connection.deleteSurroundingText(0, Int.MAX_VALUE))
    assertEquals(listOf(2, 3, 1024), forwardDeletes)
  }

  @Test
  fun hardwareForwardDeleteSendsOneForwardDeleteAndKeepsKeyUpBalanced() {
    val deletes = mutableListOf<Int>()
    val forwardDeletes = mutableListOf<Int>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onDelete = { deletes += it }
      onForwardDelete = { forwardDeletes += it }
      enabledForInput = true
    }
    val down = KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_FORWARD_DEL)
    val up = KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_FORWARD_DEL)

    assertTrue(view.onKeyDown(KeyEvent.KEYCODE_FORWARD_DEL, down))
    assertEquals(listOf(1), forwardDeletes)
    assertTrue(deletes.isEmpty())

    // The matching key-up is consumed once and never repeats the delete.
    assertTrue(view.onKeyUp(KeyEvent.KEYCODE_FORWARD_DEL, up))
    assertEquals(listOf(1), forwardDeletes)
    // An unmatched key-up keeps its ordinary meaning.
    assertFalse(view.onKeyUp(KeyEvent.KEYCODE_FORWARD_DEL, up))

    // A second press/release pair stays balanced too.
    assertTrue(view.onKeyDown(KeyEvent.KEYCODE_FORWARD_DEL, down))
    assertTrue(view.onKeyUp(KeyEvent.KEYCODE_FORWARD_DEL, up))
    assertEquals(listOf(1, 1), forwardDeletes)
    assertFalse(view.onKeyUp(KeyEvent.KEYCODE_FORWARD_DEL, up))
  }

  @Test
  fun imeLineBreaksReachTheTerminalAsEnter() {
    val text = mutableListOf<String>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onText = { text += it }
      enabledForInput = true
    }
    val connection = checkNotNull(view.onCreateInputConnection(EditorInfo()))

    // A clipboard paste or a keyboard's Return commit carries LF (or CRLF);
    // the terminal's Enter is CR, exactly as the iOS responder normalizes it.
    assertTrue(connection.commitText("one\ntwo\r\nthree", 1))
    assertTrue(connection.setComposingText("four\nfive", 1))
    assertTrue(connection.finishComposingText())
    assertEquals(listOf("one\rtwo\rthree", "four\rfive"), text)
  }

  @Test
  fun aHeldPasteChordPastesOnceAndSendsNoStrayByte() {
    var pastes = 0
    val text = mutableListOf<String>()
    val view = TerminalNativeInputView(RuntimeEnvironment.getApplication()).apply {
      onPaste = { pastes += 1 }
      onText = { text += it }
      enabledForInput = true
    }
    val meta = KeyEvent.META_CTRL_ON or KeyEvent.META_SHIFT_ON
    fun chord(repeat: Int) =
      KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_V, repeat, meta)

    assertTrue(view.onKeyDown(KeyEvent.KEYCODE_V, chord(0)))
    assertEquals(1, pastes)
    // The held repeat is the same press: no second clipboard read, and no
    // fall-through to a plain Ctrl+V byte either.
    assertTrue(view.onKeyDown(KeyEvent.KEYCODE_V, chord(1)))
    assertEquals(1, pastes)
    assertTrue(text.isEmpty())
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
