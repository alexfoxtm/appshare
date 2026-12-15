package expo.modules.appsharemirror

/**
 * Aggregate byte budget for [HomeTerminalSession]'s queued user input.
 *
 * The outbound channel is bounded by entries, not by bytes: its 32 slots may
 * each retain an arbitrarily large IME commit, because input is only chunked
 * after dequeue. This budget bounds the aggregate bytes those entries keep:
 * every admission reserves its whole size first, the writer releases it when
 * it consumes the entry, and the owner's retirement discards the accounting.
 *
 * Pure Kotlin with no Android dependency so the JVM suite can prove the
 * refusal and release behavior. Thread-safe: admission runs on the view's
 * main thread while retirement may be published from a transport thread.
 */
internal class HomeTerminalInputBudget(private val limit: Int) {
  private val lock = Any()
  private var pending = 0
  private var retired = false

  init {
    require(limit >= 0)
  }

  /** Reserves [bytes] only when the whole amount still fits the budget. */
  fun tryReserve(bytes: Int): Boolean {
    require(bytes >= 0)
    return synchronized(lock) {
      if (retired || bytes > limit - pending) {
        false
      } else {
        pending += bytes
        true
      }
    }
  }

  /** Releases exactly what one consumed entry reserved. Ignored after retirement. */
  fun release(bytes: Int) {
    require(bytes >= 0)
    synchronized(lock) {
      // A writer that resumes after retirement must not drive the count negative.
      if (retired) return
      check(bytes <= pending) { "released more input bytes than were reserved" }
      pending -= bytes
    }
  }

  /** Retires the owner: nothing new is admitted and later releases are ignored. */
  fun retire() {
    synchronized(lock) {
      retired = true
      pending = 0
    }
  }

  val bytes: Int
    get() = synchronized(lock) { pending }
}
