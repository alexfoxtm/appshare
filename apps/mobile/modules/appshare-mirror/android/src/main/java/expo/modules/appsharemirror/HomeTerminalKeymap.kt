package expo.modules.appsharemirror

/**
 * Pure Ctrl mapping for the Home Terminal's one-shot modifier.
 *
 * An IME commit or a toolbar sequence can carry more than one character, so
 * only the first character is mapped and the untouched remainder is forwarded
 * (matching iOS).
 */
internal object HomeTerminalKeymap {
  fun applyCtrl(input: String): String {
    val first = input.firstOrNull() ?: return input
    val rest = input.drop(1)
    val lower = first.lowercaseChar()
    if (lower in 'a'..'z') return (lower.code - 96).toChar() + rest
    return when (first) {
      '@', ' ' -> "\u0000$rest"
      '[' -> "\u001b$rest"
      '\\' -> "\u001c$rest"
      ']' -> "\u001d$rest"
      '^' -> "\u001e$rest"
      '_' -> "\u001f$rest"
      '?' -> "\u007f$rest"
      else -> input
    }
  }
}
