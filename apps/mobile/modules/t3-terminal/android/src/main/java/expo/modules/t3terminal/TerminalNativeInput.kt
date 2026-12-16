package expo.modules.t3terminal

import android.content.Context
import android.graphics.Color
import android.text.InputType
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import java.util.ArrayDeque

/** Caps IME-provided lengths and the text kept for their accounting. */
private const val MAX_IME_EDIT_LENGTH = 1024

/**
 * A native-only owner of a [T3TerminalView]. Input, resize and renderer replies
 * go here instead of JavaScript; no event, buffer, capture or editor path of
 * the ordinary view is used.
 */
interface TerminalNativeSink {
  fun onInput(bytes: ByteArray)

  /**
   * Gesture bytes: scroll-derived cursor keys or wheel reports. They are
   * protocol-exact, not key input, so a one-shot modifier never applies to
   * them. A sink with no separate path treats them as ordinary input.
   */
  fun onGestureInput(bytes: ByteArray) {
    onInput(bytes)
  }

  fun onResize(columns: Int, rows: Int)

  fun onReply(bytes: ByteArray)

  /**
   * A hardware paste chord (Cmd+V, Ctrl+Shift+V). The owner reads the
   * clipboard on this deliberate press; the renderer never does.
   */
  fun onPaste() {}

  /** The renderer was lost after it had worked; the owner must retire. */
  fun onUnavailable() {}
}

/** The one atomic Terminal style the Home Terminal applies to the real renderer. */
data class TerminalNativeStyle(
  val appearanceScheme: String,
  val backgroundColor: String,
  val foregroundColor: String,
  val mutedForegroundColor: String,
  val fontFamily: String,
  val fontSize: Float,
  val themeConfig: String,
)

/**
 * A text-editor responder that is deliberately not an `EditText`, so the app's
 * generic focused-text observers never receive Terminal content. It reports no
 * surrounding text and keeps only an in-memory composition, discarded on blur.
 */
internal class TerminalNativeInputView(context: Context) : View(context) {
  private val sentLengths = TerminalSentLengths()
  private val held = HashSet<Int>()
  private var composing = ""
  private var imeOwner: Any? = null

  var onText: ((String) -> Unit)? = null
  var onDelete: ((Int) -> Unit)? = null
  var onForwardDelete: ((Int) -> Unit)? = null
  var onPaste: (() -> Unit)? = null
  var enabledForInput = false
    set(value) {
      field = value
      if (!value) {
        retireImeConnection()
      }
    }

  init {
    isFocusable = true
    isFocusableInTouchMode = true
    isLongClickable = false
    setBackgroundColor(Color.TRANSPARENT)
  }

  override fun onCheckIsTextEditor(): Boolean = enabledForInput

  override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
    if (!enabledForInput) return null
    outAttrs.inputType = InputType.TYPE_CLASS_TEXT or
      InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
      InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
    outAttrs.imeOptions = EditorInfo.IME_ACTION_SEND or
      EditorInfo.IME_FLAG_NO_EXTRACT_UI or
      EditorInfo.IME_FLAG_NO_FULLSCREEN or
      EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
    // A late callback from a retired editor must not adopt the next
    // foreground presentation, even when input is enabled again.
    retireImeConnection()
    val owner = Any()
    imeOwner = owner
    return Connection(this, owner)
  }

  override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean = keyEvent(event)

  override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean = keyEvent(event)

  fun clearComposition() {
    composing = ""
    held.clear()
  }

  private fun retireImeConnection() {
    imeOwner = null
    clearComposition()
    sentLengths.clear()
  }

  private fun send(text: String) {
    if (!enabledForInput || text.isEmpty()) return
    onText?.invoke(text)
    sentLengths.append(text)
  }

  private fun commitComposition() {
    val heldText = composing
    composing = ""
    send(normalizeLineBreaks(heldText))
  }

  /**
   * Enter is CR in a terminal, but an IME commit (a keyboard's Return, a
   * clipboard paste) may carry LF or CRLF. Normalize it exactly as the iOS
   * responder does; hardware Ctrl+J keeps its own LF because it never comes
   * through a commit.
   */
  private fun normalizeLineBreaks(text: String): String =
    text.replace("\r\n", "\r").replace('\n', '\r')

  private fun keyEvent(event: KeyEvent): Boolean {
    if (!enabledForInput) return false
    if (event.action == KeyEvent.ACTION_UP) return held.remove(event.keyCode)
    if (event.action != KeyEvent.ACTION_DOWN) return false
    val handled = keyDown(event)
    if (handled) held.add(event.keyCode)
    return handled
  }

  private fun keyDown(event: KeyEvent): Boolean {
    val keyCode = event.keyCode
    // The paste chord is checked before Ctrl mapping: Ctrl+Shift+V must not
    // become a plain Ctrl+V byte. Plain Ctrl+V still falls through to it.
    // A held chord pastes once: its repeats are the same press, not new ones.
    if (keyCode == KeyEvent.KEYCODE_V &&
      (event.isMetaPressed || (event.isCtrlPressed && event.isShiftPressed))
    ) {
      val paste = onPaste
      if (paste != null) {
        if (event.repeatCount == 0) paste()
        return true
      }
    }
    when {
      keyCode == KeyEvent.KEYCODE_DEL -> {
        // Hardware DEL stays ordinary input even when there is no tracked history.
        onDelete?.invoke(sentLengths.removeCodePoints(1).coerceAtLeast(1))
      }
      keyCode == KeyEvent.KEYCODE_FORWARD_DEL -> {
        // The terminal owns everything after its cursor, as for IME forward deletes.
        onForwardDelete?.invoke(1)
      }
      keyCode == KeyEvent.KEYCODE_ENTER || keyCode == KeyEvent.KEYCODE_NUMPAD_ENTER -> {
        // Return commits held composition once, then sends CR.
        commitComposition()
        send("\r")
      }
      keyCode == KeyEvent.KEYCODE_TAB -> send("\t")
      keyCode == KeyEvent.KEYCODE_ESCAPE -> send("\u001b")
      keyCode == KeyEvent.KEYCODE_DPAD_UP -> send("\u001b[A")
      keyCode == KeyEvent.KEYCODE_DPAD_DOWN -> send("\u001b[B")
      keyCode == KeyEvent.KEYCODE_DPAD_LEFT -> send("\u001b[D")
      keyCode == KeyEvent.KEYCODE_DPAD_RIGHT -> send("\u001b[C")
      event.isCtrlPressed && keyCode in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z ->
        send((keyCode - KeyEvent.KEYCODE_A + 1).toChar().toString())
      !event.isCtrlPressed && !event.isAltPressed && !event.isMetaPressed &&
        isTextCodePoint(event.unicodeChar) ->
        send(String(Character.toChars(event.unicodeChar)))
      // Anything else keeps its ordinary meaning: never consume an unrelated key.
      else -> return false
    }
    return true
  }

  /**
   * Dead keys report a combining accent, sometimes flagged with
   * [KeyCharacterMap.COMBINING_ACCENT], which is not a code point at all; a lone
   * surrogate half is not text either. Both must stay away from
   * [Character.toChars] and the terminal.
   */
  private fun isTextCodePoint(value: Int): Boolean =
    value != 0 &&
      Character.isValidCodePoint(value) &&
      (value and KeyCharacterMap.COMBINING_ACCENT) == 0 &&
      value !in 0xD800..0xDFFF

  private inner class Connection(target: View, private val owner: Any) : BaseInputConnection(target, false) {
    private fun isCurrent(): Boolean = enabledForInput && imeOwner === owner

    override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
      if (!isCurrent()) return false
      composing = ""
      if (text != null) send(normalizeLineBreaks(text.toString()))
      return true
    }

    override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
      if (!isCurrent()) return false
      composing = text?.toString().orEmpty()
      return true
    }

    override fun finishComposingText(): Boolean {
      if (!isCurrent()) return false
      commitComposition()
      return true
    }

    override fun setComposingRegion(start: Int, end: Int): Boolean = isCurrent()

    override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
      if (!isCurrent()) return false
      if (beforeLength > 0) {
        // These lengths are UTF-16 units.
        val count = sentLengths.removeUnits(beforeLength)
        if (count > 0) onDelete?.invoke(count)
      }
      forwardDeletes(afterLength)
      return true
    }

    override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean {
      if (!isCurrent()) return false
      if (beforeLength > 0) {
        // These lengths are code points.
        val count = sentLengths.removeCodePoints(beforeLength)
        if (count > 0) onDelete?.invoke(count)
      }
      forwardDeletes(afterLength)
      return true
    }

    /**
     * The terminal owns everything after its cursor, so a forward delete is
     * its ESC[3~ key: one per requested unit, bounded like tracked text.
     */
    private fun forwardDeletes(afterLength: Int) {
      if (afterLength <= 0) return
      onForwardDelete?.invoke(afterLength.coerceAtMost(MAX_IME_EDIT_LENGTH))
    }

    override fun sendKeyEvent(event: KeyEvent): Boolean = isCurrent() && keyEvent(event)

    override fun performEditorAction(editorAction: Int): Boolean {
      if (!isCurrent()) return false
      if (editorAction == EditorInfo.IME_ACTION_SEND) {
        commitComposition()
        send("\r")
      }
      return true
    }

    override fun closeConnection() {
      if (isCurrent()) retireImeConnection()
      super.closeConnection()
    }

    override fun getEditable(): android.text.Editable? = null

    override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence = ""

    override fun getTextAfterCursor(n: Int, flags: Int): CharSequence = ""

    override fun getSelectedText(flags: Int): CharSequence? = null

    override fun getCursorCapsMode(reqModes: Int): Int = 0

    override fun setSelection(start: Int, end: Int): Boolean = true

    override fun requestCursorUpdates(cursorUpdateMode: Int): Boolean = false

    override fun clearMetaKeyStates(states: Int): Boolean = true

    override fun reportFullscreenMode(enabled: Boolean): Boolean = true

    override fun performContextMenuAction(id: Int): Boolean = false
  }
}

/**
 * Length-only record of what the hidden editor already sent, so IME deletes
 * map back to DEL without retaining any Terminal text. Each entry is the
 * UTF-16 length of one code point; the split-surrogate accounting matches the
 * original [TerminalSentText] without its text buffer.
 */
internal class TerminalSentLengths {
  private val codePointUnits = ArrayDeque<Int>()
  private var units = 0
  // The last code point was split: its low half was deleted and its high half
  // is retained only for the IME's UTF-16 unit accounting.
  private var deletedHighSurrogate = false

  fun append(text: CharSequence) {
    discardDeletedSurrogate()
    var index = 0
    while (index < text.length) {
      val count = Character.charCount(Character.codePointAt(text, index))
      codePointUnits.addLast(count)
      units += count
      index += count
    }
    while (units > MAX_IME_EDIT_LENGTH && codePointUnits.isNotEmpty()) {
      units -= codePointUnits.removeFirst()
    }
  }

  /** Removes UTF-16 units and returns the DELs the original editor would send. */
  fun removeUnits(unitsToRemove: Int): Int {
    if (unitsToRemove <= 0) return 0
    val hadLoneHigh = deletedHighSurrogate
    var remaining = unitsToRemove
    var removed = 0
    var split = false
    while (remaining > 0 && codePointUnits.isNotEmpty()) {
      val last = codePointUnits.removeLast()
      units -= last
      if (remaining < last) {
        // The boundary splits a surrogate pair: the low half is gone and the
        // high half stays so the next IME delete does not count it twice.
        codePointUnits.addLast(last - remaining)
        units += last - remaining
        removed += 1
        remaining = 0
        split = true
      } else {
        remaining -= last
        removed += 1
      }
    }
    deletedHighSurrogate = split
    removed += remaining
    return (if (hadLoneHigh) removed - 1 else removed).coerceIn(0, MAX_IME_EDIT_LENGTH)
  }

  /** Removes code points and returns the requested count like [TerminalSentText]. */
  fun removeCodePoints(count: Int): Int {
    discardDeletedSurrogate()
    var remaining = count
    while (remaining > 0 && codePointUnits.isNotEmpty()) {
      units -= codePointUnits.removeLast()
      remaining -= 1
    }
    return count.coerceIn(0, MAX_IME_EDIT_LENGTH)
  }

  fun clear() {
    codePointUnits.clear()
    units = 0
    deletedHighSurrogate = false
  }

  private fun discardDeletedSurrogate() {
    if (!deletedHighSurrogate) return
    if (codePointUnits.isNotEmpty()) units -= codePointUnits.removeLast()
    deletedHighSurrogate = false
  }
}
