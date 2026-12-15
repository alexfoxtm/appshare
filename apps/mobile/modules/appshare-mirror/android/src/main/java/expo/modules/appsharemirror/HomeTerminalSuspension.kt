package expo.modules.appsharemirror

/**
 * The bounded foreground-loss state of one already opened Home Terminal.
 *
 * A short loss (app switch, notification shade, fold, rotation) suspends the
 * owner instead of ending it: the same claim, attachment and link stay, while
 * input is off. An explicit close, a locked or non-interactive display, or the
 * bound expiring ends it. A repeated loss never extends the bound, and time is
 * injected so the offline vectors prove every transition.
 */
internal class HomeTerminalSuspension(private val boundMillis: Long) {
  enum class Resume { RESUMED, EXPIRED }

  @Volatile private var sinceMillis: Long? = null

  val isSuspended: Boolean get() = sinceMillis != null

  /** Starts the one bounded suspension. Returns false for a repeat. */
  fun suspend(nowMillis: Long): Boolean {
    if (sinceMillis != null) return false
    sinceMillis = nowMillis
    return true
  }

  fun remainingMillis(nowMillis: Long): Long {
    val since = sinceMillis ?: return 0
    return (boundMillis - (nowMillis - since)).coerceAtLeast(0)
  }

  fun expired(nowMillis: Long): Boolean {
    val since = sinceMillis ?: return false
    return nowMillis - since >= boundMillis
  }

  /**
   * Ends the suspension. EXPIRED means the bound passed while the process was
   * frozen: the caller must end the owner instead of resuming it.
   */
  fun resume(nowMillis: Long): Resume {
    if (sinceMillis == null) return Resume.RESUMED
    val expired = expired(nowMillis)
    sinceMillis = null
    return if (expired) Resume.EXPIRED else Resume.RESUMED
  }

  fun clear() {
    sinceMillis = null
  }

  companion object {
    /**
     * The one policy bound. The Mac keeps the non-resumable PTY only while
     * this link stays open, so a hidden Terminal never holds it longer.
     */
    const val BOUND_MILLIS = 120_000L

    /** A locked or non-interactive display is never a suspension. */
    fun isLocked(interactive: Boolean, keyguardLocked: Boolean): Boolean =
      !interactive || keyguardLocked
  }
}
