package expo.modules.appsharemirror

/**
 * Coalesces a burst of samples into one application per display frame.
 *
 * The caller updates its model on every sample and [offers][offer] the action
 * that applies it. The first offer of a burst returns the frame token to
 * schedule; every later offer in the same burst only replaces the action, so
 * the frame applies the newest state once. [frame] consumes a token exactly
 * once: a callback that runs after [cancel], or an older one that runs after
 * a new burst was scheduled, is rejected - nothing applies after a stroke
 * ends or its view detaches.
 *
 * Pure Kotlin: the view drives it from a Choreographer callback, the tests
 * drive it by hand. One instance is reused per view and allocates nothing.
 */
internal class MirrorFrameCoalescer<T : Any> {
  private var latest: T? = null
  private var nextToken = 1L
  private var pendingToken = 0L

  /** True while a frame is scheduled and neither ran nor was cancelled. */
  val isPending: Boolean get() = pendingToken != 0L

  /**
   * Records [value] as the newest state. Returns the token of the frame to
   * schedule, or null when one is already pending: that frame will apply
   * [value] because it reads the latest state when it runs.
   */
  fun offer(value: T): Long? {
    latest = value
    if (pendingToken != 0L) return null
    val token = nextToken
    nextToken += 1
    pendingToken = token
    return token
  }

  /**
   * The frame for [token] runs: returns the newest state once, or null when
   * this token was cancelled or superseded by a later burst.
   */
  fun frame(token: Long): T? {
    if (token == 0L || pendingToken != token) return null
    pendingToken = 0L
    val value = latest
    latest = null
    return value
  }

  /** Drops the pending frame: its callback, whenever it runs, applies nothing. */
  fun cancel() {
    pendingToken = 0L
    latest = null
  }
}
