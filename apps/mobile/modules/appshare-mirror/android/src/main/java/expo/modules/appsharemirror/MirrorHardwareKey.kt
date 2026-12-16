package expo.modules.appsharemirror

import android.view.KeyEvent

/**
 * The hardware keyboard's mapping onto the Mac's key path: which Android key
 * is which USB HID usage, the modifier bits one key event carries, and whether
 * a press is a Mac shortcut or typing.
 *
 * Pure integers in and out: the view owns the lease, the IME and dispatch.
 * Values are HID usages the Mac translates; this device never sends an Android
 * or Mac key code.
 */
internal object MirrorHardwareKey {
  /** Control or Meta (Command on the Mac) make a press a shortcut. */
  const val CHORD_MODIFIERS = KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON

  fun isChord(metaState: Int): Boolean = (metaState and CHORD_MODIFIERS) != 0

  /** UIKeyModifierFlags bits the key event schema carries. */
  fun modifiers(metaState: Int): Long {
    var bits = 0L
    if ((metaState and KeyEvent.META_SHIFT_ON) != 0) bits = bits or MirrorHid.SHIFT
    if ((metaState and KeyEvent.META_CTRL_ON) != 0) bits = bits or MirrorHid.CONTROL
    if ((metaState and KeyEvent.META_ALT_ON) != 0) bits = bits or MirrorHid.OPTION
    if ((metaState and KeyEvent.META_META_ON) != 0) bits = bits or MirrorHid.COMMAND
    return bits
  }

  /**
   * AltGr types a character (Alt plus a printable result), so that press stays
   * text instead of becoming a Control/Option chord.
   */
  fun isAltGr(metaState: Int, unicodeChar: Int): Boolean =
    (metaState and KeyEvent.META_ALT_ON) != 0 && text(unicodeChar) != null

  /**
   * The special keys the mirror always sends: editing, navigation and the
   * function keys, each a key the Mac's own table answers.
   */
  fun specialUsage(keyCode: Int): Int? = when (keyCode) {
    KeyEvent.KEYCODE_DEL -> MirrorHid.BACKSPACE
    KeyEvent.KEYCODE_FORWARD_DEL -> MirrorHid.DELETE_FORWARD
    KeyEvent.KEYCODE_TAB -> MirrorHid.TAB
    KeyEvent.KEYCODE_ESCAPE -> MirrorHid.ESCAPE
    KeyEvent.KEYCODE_DPAD_RIGHT -> MirrorHid.RIGHT
    KeyEvent.KEYCODE_DPAD_LEFT -> MirrorHid.LEFT
    KeyEvent.KEYCODE_DPAD_DOWN -> MirrorHid.DOWN
    KeyEvent.KEYCODE_DPAD_UP -> MirrorHid.UP
    KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> MirrorHid.RETURN
    KeyEvent.KEYCODE_MOVE_HOME -> MirrorHid.HOME
    KeyEvent.KEYCODE_MOVE_END -> MirrorHid.END
    KeyEvent.KEYCODE_PAGE_UP -> MirrorHid.PAGE_UP
    KeyEvent.KEYCODE_PAGE_DOWN -> MirrorHid.PAGE_DOWN
    in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> MirrorHid.F1 + (keyCode - KeyEvent.KEYCODE_F1)
    else -> null
  }

  /**
   * Printable keys a Command/Control chord can carry, by Android key code.
   * Zero for a key with no HID usage: the chord then falls through, never
   * typed as text under a modifier the Mac is not holding.
   */
  fun chordUsage(keyCode: Int): Int = when (keyCode) {
    in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> keyCode - KeyEvent.KEYCODE_A + 4
    in KeyEvent.KEYCODE_1..KeyEvent.KEYCODE_9 -> keyCode - KeyEvent.KEYCODE_1 + 30
    KeyEvent.KEYCODE_0 -> 39
    KeyEvent.KEYCODE_SPACE -> MirrorHid.SPACE
    KeyEvent.KEYCODE_GRAVE -> 53
    KeyEvent.KEYCODE_MINUS -> 45
    KeyEvent.KEYCODE_EQUALS -> 46
    KeyEvent.KEYCODE_LEFT_BRACKET -> 47
    KeyEvent.KEYCODE_RIGHT_BRACKET -> 48
    KeyEvent.KEYCODE_BACKSLASH -> 49
    KeyEvent.KEYCODE_SEMICOLON -> 51
    KeyEvent.KEYCODE_APOSTROPHE -> 52
    KeyEvent.KEYCODE_COMMA -> 54
    KeyEvent.KEYCODE_PERIOD -> 55
    KeyEvent.KEYCODE_SLASH -> 56
    else -> 0
  }

  /**
   * The text one key event types, or null. A printable code point only: a
   * control character is a shortcut's or the IME's own business, and the line
   * and paragraph separators are not text this wire carries. A dead key sets
   * [android.view.KeyCharacterMap.COMBINING_ACCENT], which is no code point.
   */
  fun text(unicodeChar: Int): String? {
    if (unicodeChar == 0 || !Character.isValidCodePoint(unicodeChar)) return null
    if (Character.isISOControl(unicodeChar)) return null
    val type = Character.getType(unicodeChar)
    if (type == Character.LINE_SEPARATOR.toInt() || type == Character.PARAGRAPH_SEPARATOR.toInt()) {
      return null
    }
    return String(Character.toChars(unicodeChar))
  }
}
