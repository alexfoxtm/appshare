package expo.modules.appsharemirror

/**
 * Latest-wins resize staging for [HomeTerminalSession].
 *
 * A resize is a fact, never a queue: layout bursts must not occupy more than
 * one slot of the bounded outbound channel, or the next user input or VT
 * reply hits the fatal overflow path. This keeps at most one replaceable
 * pending size plus at most one queued resize notification; every newer size
 * supersedes the older pending one and the final size always wins.
 *
 * The last size the host really received is kept too: returning to it
 * supersedes an unsent change instead of sending a duplicate, as the iOS
 * session does with its committed grid. A resize that has left the channel but
 * not committed yet is tracked as in flight, so a rollback during that window
 * still goes out: the in-flight write may move the host to another grid.
 *
 * Pure Kotlin with no Android dependency so the JVM suite can prove the
 * bound under a blocked channel. `tryEnqueue` is the channel's non-suspending
 * send (true on success); it runs while holding the internal lock, which is
 * safe because it never suspends.
 */
internal class HomeTerminalResizeCoalescer {
  private val lock = Any()
  private var pending: HomeTerminalProtocol.Size? = null
  private var queued = false
  private var committed: HomeTerminalProtocol.Size? = null
  private var inFlight: HomeTerminalProtocol.Size? = null

  /** Pre-ready staging: remember the latest size without touching the channel. */
  fun stage(next: HomeTerminalProtocol.Size) = synchronized(lock) {
    pending = next
  }

  /**
   * Stage [next] as the latest size and, when no resize is queued, move it
   * into the channel via [tryEnqueue]. A full channel keeps the newest size
   * pending for the writer's next drain.
   */
  fun offer(
    next: HomeTerminalProtocol.Size,
    tryEnqueue: (HomeTerminalProtocol.Size) -> Boolean
  ): Boolean = synchronized(lock) {
    // The host already has this grid and nothing is queued or in flight that
    // could change it: an unsent intermediate size is superseded, not sent
    // late. With a write in flight the rollback must go out.
    if (next == committed && !queued && inFlight == null) {
      pending = null
      return@synchronized false
    }
    pending = next
    flushLocked(tryEnqueue)
  }

  /**
   * Move the pending size into the channel when no resize is queued.
   * Returns true when a resize is now queued.
   */
  fun flush(tryEnqueue: (HomeTerminalProtocol.Size) -> Boolean): Boolean = synchronized(lock) {
    flushLocked(tryEnqueue)
  }

  private fun flushLocked(tryEnqueue: (HomeTerminalProtocol.Size) -> Boolean): Boolean {
    val next = pending ?: return queued
    if (queued) return true
    if (tryEnqueue(next)) {
      pending = null
      queued = true
      return true
    }
    return false
  }

  /**
   * Called when the writer dequeues a resize carrying [item].
   * Marks the queue slot free and folds any newer pending size into this
   * write so the wire carries the latest grid in a single frame.
   *
   * Returns null when the latest size is the one the host already has: the
   * write would be a duplicate, so the writer skips it. A returned size is in
   * flight until [settle] or [abandon].
   */
  fun consume(item: HomeTerminalProtocol.Size): HomeTerminalProtocol.Size? =
    synchronized(lock) {
      queued = false
      val latest = pending ?: item
      pending = null
      if (latest == committed) {
        null
      } else {
        inFlight = latest
        latest
      }
    }

  /** Records the grid the host received, after a resize or the open write. */
  fun settle(item: HomeTerminalProtocol.Size) = synchronized(lock) {
    committed = item
    inFlight = null
  }

  /** The in-flight write did not commit, so the committed grid is unchanged. */
  fun abandon() = synchronized(lock) {
    inFlight = null
  }

  /** Discards all staged state, e.g. when the owner retires. */
  fun clear() = synchronized(lock) {
    pending = null
    queued = false
    committed = null
    inFlight = null
  }

  internal val pendingForTest: HomeTerminalProtocol.Size?
    get() = synchronized(lock) { pending }

  internal val queuedForTest: Boolean
    get() = synchronized(lock) { queued }

  internal val inFlightForTest: HomeTerminalProtocol.Size?
    get() = synchronized(lock) { inFlight }
}
