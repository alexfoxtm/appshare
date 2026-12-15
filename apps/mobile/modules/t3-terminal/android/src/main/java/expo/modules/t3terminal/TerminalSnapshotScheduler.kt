package expo.modules.t3terminal

/** A posted display-frame callback that can still be withdrawn before it runs. */
internal fun interface SnapshotFrameHandle {
  fun cancel()
}

/**
 * Schedules terminal snapshot decodes on display frames and owns the posted
 * callback's lifetime.
 *
 * Output is always fed to the renderer immediately; only the snapshot decode
 * that turns it into a drawn frame waits for a frame. The first request of a
 * burst posts one callback and every later request in the same burst reuses
 * it, so the frame decodes once with the state after all of them.
 * [TerminalSnapshotCoalescer] makes each posted callback carry its own token:
 * one that runs after [cancel] or [flush], or after a newer burst was posted,
 * applies nothing and never consumes that newer burst. [flush] keeps the
 * newest state when its owner is torn down.
 */
internal class TerminalSnapshotScheduler(
  private val postFrame: (onFrame: () -> Unit) -> SnapshotFrameHandle,
  private val render: () -> Unit,
) {
  private val frames = TerminalSnapshotCoalescer()
  private var posted: SnapshotFrameHandle? = null

  /** True while a frame is scheduled and neither ran, was flushed nor cancelled. */
  val isPending: Boolean get() = frames.isPending

  /** Asks for one frame for the current burst; a burst already posted reuses it. */
  fun schedule() {
    val token = frames.request() ?: return
    var handle: SnapshotFrameHandle? = null
    handle = postFrame {
      // Only the newest callback clears the handle: an older one that still
      // runs must not orphan the callback posted for the newer burst.
      if (posted === handle) posted = null
      if (frames.frame(token)) render()
    }
    posted = handle
  }

  /** Claims the pending frame for an immediate render at teardown. */
  fun flush() {
    val handle = posted ?: return
    posted = null
    if (!frames.flush()) return
    handle.cancel()
    render()
  }

  /** Drops the pending frame: its posted callback, whenever it runs, applies nothing. */
  fun cancel() {
    val handle = posted ?: return
    posted = null
    frames.cancel()
    handle.cancel()
  }
}
