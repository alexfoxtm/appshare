package expo.modules.appsharemirror

/**
 * The paired-Mac Terminal strip's exact bytes and its one-shot modifiers,
 * kept pure so the offline JVM suite proves every key. Arrows follow DECCKM:
 * a full-screen program that enables application cursor keys expects `ESC O A`,
 * a shell in normal mode `ESC [ A`. A modified arrow is `CSI 1;<mod> A` in both.
 */
internal object HomeTerminalKeys {
  enum class Modifier { NONE, CTRL, META }

  /** Every fixed key the module admits, including the local actions. */
  val KEYS: Set<String> = setOf(
    "up", "down", "left", "right", "esc", "cmd", "ctrl", "tab", "clear", "tilde", "pipe",
    "slash", "dash", "keyboard", "paste",
  )

  /** The unmodified bytes for one key, or null for a local action. */
  fun base(key: String, cursorKeysApplication: Boolean): String? = when (key) {
    "up" -> arrow("A", cursorKeysApplication)
    "down" -> arrow("B", cursorKeysApplication)
    "right" -> arrow("C", cursorKeysApplication)
    "left" -> arrow("D", cursorKeysApplication)
    "esc" -> "\u001b"
    "tab" -> "\t"
    "tilde" -> "~"
    "pipe" -> "|"
    "slash" -> "/"
    "dash" -> "-"
    else -> null
  }

  private fun arrow(final: String, cursorKeysApplication: Boolean): String =
    if (cursorKeysApplication) "\u001bO$final" else "\u001b[$final"

  /** A second press of the latched modifier releases it; another replaces it. */
  fun toggled(current: Modifier, key: String): Modifier {
    val target = when (key) {
      "cmd" -> Modifier.META
      "ctrl" -> Modifier.CTRL
      else -> Modifier.NONE
    }
    return if (current == target) Modifier.NONE else target
  }

  /**
   * The one-shot modifier meeting the next user input. Null suppresses it:
   * Cmd+V is the host paste chord and this Terminal never forwards it.
   */
  fun apply(modifier: Modifier, text: String): String? {
    if (modifier == Modifier.NONE) return text
    if (modifier == Modifier.META && text.equals("v", ignoreCase = true)) return null
    val final = arrowFinal(text)
    if (final != null) return "\u001b[1;${if (modifier == Modifier.CTRL) 5 else 3}$final"
    return if (modifier == Modifier.CTRL) applyCtrl(text) else "\u001b$text"
  }

  /** The legacy Ctrl encoding: a letter becomes its C0 byte, controls as xterm. */
  fun applyCtrl(input: String): String {
    val first = input.firstOrNull() ?: return input
    val rest = input.drop(1)
    val lower = first.lowercaseChar()
    if (lower in 'a'..'z') return (lower.code - 96).toChar() + rest
    val mapped = when (first) {
      '@', ' ' -> '\u0000'
      '[' -> '\u001b'
      '\\' -> '\u001c'
      ']' -> '\u001d'
      '^' -> '\u001e'
      '_' -> '\u001f'
      '?' -> '\u007f'
      else -> return input
    }
    return mapped + rest
  }

  /** The final byte of an arrow sequence in either mode, or null. */
  private fun arrowFinal(text: String): Char? {
    if (text.length != 3 || text[0] != '\u001b' || (text[1] != '[' && text[1] != 'O')) return null
    val final = text[2]
    return if (final in "ABCD") final else null
  }
}
