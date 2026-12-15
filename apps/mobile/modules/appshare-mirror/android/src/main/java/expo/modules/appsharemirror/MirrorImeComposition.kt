package expo.modules.appsharemirror

/**
 * The IME's marked text for one mirror editor. Marked text is held here and
 * never sent while composing: an explicit commit replaces it and delivers that
 * text, a finish delivers what is still held, and each delivers at most once.
 * Every callback is gated by [current]; invalidation drops what is held, so a
 * retired editor can never deliver it later.
 */
internal class MirrorImeComposition(
  private val current: () -> Boolean,
  private val deliver: (CharSequence) -> Unit,
) {
  private val held = StringBuilder()

  fun setComposingText(text: CharSequence?): Boolean {
    if (!current()) return true
    held.clear()
    if (text != null) held.append(text)
    return true
  }

  fun commitText(text: CharSequence?): Boolean {
    if (!current()) return true
    held.clear()
    if (!text.isNullOrEmpty()) deliver(text)
    return true
  }

  /** A finished composition is committed text: deliver what is held once. */
  fun finishComposingText(): Boolean {
    if (!current()) {
      held.clear()
      return true
    }
    if (held.isEmpty()) return true
    val text = held.toString()
    held.clear()
    deliver(text)
    return true
  }

  fun discard() {
    held.clear()
  }
}
