package expo.modules.appsharemirror

/**
 * Why the kind-44 writer was asked for a keyframe.
 *
 * [RECOVERY] restores a lost reference chain: the picture stays frozen until a
 * keyframe renders. [LIFT] sharpens a pinch that settled above fit and can be
 * dropped without the person losing the picture.
 */
internal enum class MirrorKeyframeReason { RECOVERY, LIFT }

/**
 * The one kind-44 floor, shared by every asker.
 *
 * The decoder's recovery asks and the view's lift ask each keep their own
 * throttle, so either can arrive right after the other wrote and put two
 * requests inside the documented one-a-second window. This is the writer's
 * own floor, keyed to the current picture grant:
 *
 * - at most one write per [minInterval];
 * - a lift ask never writes while the window is closed: it is dropped, and
 *   the next settle offers a fresh one;
 * - a recovery ask is never lost to the window: it owns the next opening,
 *   and a lift ask in between can neither take it nor delay it.
 *
 * A different grant is a new interruption: its first ask writes at once.
 * Times are a monotonic clock in the same unit as [minInterval]; nothing here
 * reads a clock.
 */
internal class MirrorKeyframeThrottle(private val minInterval: Long = MIN_INTERVAL) {
  sealed interface Decision {
    /** Write the kind-44 request now. */
    data object Write : Decision

    /** The recovery ask owns the next write, at [at]. */
    data class Wait(val at: Long) : Decision

    /** A lift ask inside the window: no write, nothing kept. */
    data object Drop : Decision
  }

  private var grant: Any? = null
  private var lastWriteAt: Long? = null
  private var lastCommitAt: Long? = null
  private var recoveryAt: Long? = null

  /** One ask for [grant] made at [now]. */
  fun offer(grant: Any, reason: MirrorKeyframeReason, now: Long): Decision {
    if (this.grant != grant) {
      this.grant = grant
      lastWriteAt = null
      lastCommitAt = null
      recoveryAt = null
    }
    val openAt = lastWriteAt?.let { it + minInterval }
    // A recovery waiting for the opening owns it even before its flush runs.
    if (reason == MirrorKeyframeReason.LIFT && recoveryAt != null) {
      return Decision.Drop
    }
    if (openAt == null || now >= openAt) {
      recoveryAt = null
      lastWriteAt = now
      return Decision.Write
    }
    if (reason == MirrorKeyframeReason.LIFT) return Decision.Drop
    recoveryAt = openAt
    return Decision.Wait(openAt)
  }

  /** The picture moved: no waiting ask survives it. The window itself stays. */
  fun retire() {
    recoveryAt = null
  }

  /**
   * The floor at the wire, where the ask actually goes out: a queued write can
   * leave long after [offer] admitted it. False keeps the caller's recovery
   * pending; [nextOpening] is when to offer it again.
   */
  fun commit(now: Long): Boolean {
    val last = lastCommitAt
    if (last != null && now - last < minInterval) return false
    lastCommitAt = now
    return true
  }

  /** The next wire opening after a refused [commit]. */
  fun nextOpening(): Long? = lastCommitAt?.plus(minInterval)

  /** Keeps a recovery for [at], so a lift can never take that opening. */
  fun reserve(at: Long) {
    recoveryAt = at
  }

  companion object {
    /** The documented kind-44 limit: one request a second. */
    const val MIN_INTERVAL = 1_000_000_000L
  }
}
