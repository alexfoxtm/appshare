package expo.modules.t3terminal

/**
 * Coalesces terminal snapshot renders into one per display frame.
 *
 * Output is always fed to the renderer immediately; only the snapshot decode
 * that turns it into a drawn frame waits for a frame. The first request of a
 * burst returns the token to post and every later request in the same burst
 * reuses it, so the frame decodes once with the state after all of them.
 * [frame] consumes a token exactly once: a callback that runs after [cancel]
 * or [flush] applies nothing, and a stale callback never consumes a newer
 * burst. [flush] keeps the newest state when its owner is torn down.
 *
 * Pure Kotlin: the view posts the token through Choreographer, the tests run
 * frames by hand.
 */
internal class TerminalSnapshotCoalescer {
  private var nextToken = 1L
  private var pendingToken = 0L

  /** True while a frame is scheduled and neither ran, was flushed nor cancelled. */
  val isPending: Boolean get() = pendingToken != 0L

  /**
   * Returns the token of the frame to schedule, or null when one is already
   * pending: that frame renders the state after this request too.
   */
  fun request(): Long? {
    if (pendingToken != 0L) return null
    val token = nextToken
    nextToken += 1
    pendingToken = token
    return token
  }

  /** The frame for [token] runs: true once, while it is still the pending burst. */
  fun frame(token: Long): Boolean {
    if (token == 0L || pendingToken != token) return false
    pendingToken = 0L
    return true
  }

  /** Claims the pending frame for an immediate render at teardown. */
  fun flush(): Boolean {
    if (pendingToken == 0L) return false
    pendingToken = 0L
    return true
  }

  /** Drops the pending frame: its posted callback, whenever it runs, applies nothing. */
  fun cancel() {
    pendingToken = 0L
  }
}
