package expo.modules.appsharemirror

/**
 * One queued IME show retry. [stillOurs] is evaluated when the retry runs, not
 * when it was posted: by then the keyboard may no longer be wanted, or another
 * view may own the presentation after a detach and rehost. A retry that no
 * longer owns the ask does nothing, so it can never clear a newer owner's
 * wanted state or record a blur for it.
 */
internal class MirrorKeyboardShowRetry(
  private val attempt: Int,
  private val latestAttempt: () -> Int,
  private val stillOurs: () -> Boolean,
  private val show: () -> Boolean,
  private val onRefused: () -> Unit,
) {
  fun run() {
    if (attempt != latestAttempt() || !stillOurs()) return
    if (show()) return
    onRefused()
  }
}
