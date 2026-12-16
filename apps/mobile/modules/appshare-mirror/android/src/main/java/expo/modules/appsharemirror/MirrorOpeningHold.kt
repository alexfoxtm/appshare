package expo.modules.appsharemirror

/**
 * The one-frame hold a replaced picture leaves on its surface while the next
 * one opens.
 *
 * A display switch revokes the old grant before the new one draws. Instead of
 * hiding the surface, it keeps exactly the frame it already has - dimmed, never
 * interactive - until the first frame of the new picture replaces it, or until
 * the opening's own deadline passes. The hold is one frame and one deadline: a
 * repeat never extends it, and a lost grant, another owner or a passed deadline
 * releases it.
 *
 * A window switch never reaches this hold: a window can be asked for only
 * while nothing is shared, so its connection is already closed and the old
 * picture is gone before the new window opens.
 *
 * The same decisions are proven offline here and in the iOS
 * `MirrorOpeningHoldProbe`; time is injected so nothing sleeps.
 */
internal class MirrorOpeningHold {
  enum class Decision {
    /** Nothing is held and nothing changed. */
    IDLE,

    /** A held frame stays on screen. */
    HOLD,

    /** The held frame must go now. */
    RELEASE,
  }

  /** A frame is held right now. */
  var isHolding: Boolean = false
    private set

  /** The connection the held frame belongs to. Only that same live owner may keep it. */
  private var owner: Int? = null

  /** Nanoseconds left of the opening's own deadline. The hold never outlives it. */
  private var remainingNanos: Long? = null

  /**
   * Starts the one hold. False when one is already held (a repeat) or the
   * deadline already passed, in which case nothing is kept.
   */
  fun begin(owner: Int, remainingNanos: Long): Boolean {
    if (isHolding || remainingNanos <= 0) return false
    isHolding = true
    this.owner = owner
    this.remainingNanos = remainingNanos
    return true
  }

  /**
   * One later look at the live connection. Holding continues only for the
   * same owner and before the deadline; a lost grant or another owner
   * releases it. The deadline only ever shortens.
   */
  fun keep(ingressOwner: Int?, remainingNanos: Long?): Decision {
    if (!isHolding) return Decision.IDLE
    val held = owner ?: return release()
    if (ingressOwner != held) return release()
    if (remainingNanos != null) {
      this.remainingNanos = minOf(this.remainingNanos ?: remainingNanos, remainingNanos)
      if (remainingNanos <= 0) return release()
    }
    return Decision.HOLD
  }

  /** The new picture drew: the hold is over and its frame was replaced. */
  fun drawn(): Decision = release()

  /**
   * Ends the hold without deciding anything else. Always safe to call: a hold
   * that was not active changes nothing, so a late release can never clear a
   * picture it does not own.
   */
  fun release(): Decision {
    if (!isHolding) return Decision.IDLE
    isHolding = false
    owner = null
    remainingNanos = null
    return Decision.RELEASE
  }

  companion object {
    /**
     * Whether a replaced picture may be held at all: a frame was presented,
     * and the next grant belongs to the same live connection. Another Mac (a
     * new owner) never inherits it.
     */
    fun admits(hadFrame: Boolean, ingressOwner: Int?, displayOwner: Int?): Boolean =
      hadFrame && ingressOwner != null && ingressOwner == displayOwner
  }
}
