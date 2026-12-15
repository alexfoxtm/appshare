package expo.modules.appsharemirror

/**
 * One IME deletion request for a mirror editor. The remote text is not held
 * here, so both InputConnection length APIs - UTF-16 units and code points -
 * take the same path: each direction is bounded to [MAX_DELETES] taps and
 * forwarded as one action, and a request from a retired editor is dropped
 * instead of reaching the next grant. Every callback is gated by [current].
 */
internal class MirrorImeDeletion(
  private val current: () -> Boolean,
  private val delete: (backspace: Int, forward: Int) -> Unit,
) {
  fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean =
    request(beforeLength, afterLength)

  /**
   * Code-point lengths are not converted: the editor that owns the remote
   * text decides how much one delete tap removes, so a code-point count takes
   * the same bounded tap path as a char count.
   */
  fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
    request(beforeLength, afterLength)

  private fun request(beforeLength: Int, afterLength: Int): Boolean {
    if (!current()) return true
    delete(beforeLength.coerceIn(0, MAX_DELETES), afterLength.coerceIn(0, MAX_DELETES))
    return true
  }

  companion object {
    const val MAX_DELETES = 64
  }
}
