package expo.modules.appsharemirror

/**
 * The marks the touch feedback overlay draws over the Mirror picture, decided
 * without a view: one ripple for a click, a distinct double ripple for a
 * secondary click, and a ring under the finger while a hold or drag is active.
 *
 * The overlay only paints what [ripples] and [holds] return and stops
 * invalidating once [isActive] is false, so nothing repaints while idle. Time
 * is a parameter, so every lifetime is unit tested with a plain clock.
 *
 * With the system's animations off, the same events leave a brief static mark:
 * a shorter ripple, one ripple instead of two, and no ring fade.
 */
class MirrorTouchFeedback(val animationsEnabled: Boolean = true) {
  enum class ClickKind { PRIMARY, SECONDARY }

  class Ripple internal constructor(
    val at: MirrorGeometry.Point,
    val kind: ClickKind,
    val start: Long,
    val end: Long,
  )

  class Hold internal constructor(at: MirrorGeometry.Point, val start: Long) {
    var at: MirrorGeometry.Point = at
      private set

    var dragAt: Long? = null
      private set

    var endAt: Long? = null
      private set

    internal fun move(to: MirrorGeometry.Point) {
      at = to
    }

    internal fun drag(now: Long) {
      if (dragAt == null) dragAt = now
    }

    internal fun end(now: Long) {
      if (endAt == null) endAt = now
    }
  }

  /** 480 ms animated; a brief static mark when the system removes animations. */
  val rippleLength: Long = if (animationsEnabled) 480L else 300L

  /** The second ring of a secondary click trails the first. */
  val secondaryDelay: Long = 90L

  /** The ring fades after release; with no animations it goes at once. */
  val holdFade: Long = if (animationsEnabled) 200L else 0L

  private val liveRipples = ArrayList<Ripple>(3)
  private val liveHolds = ArrayList<Hold>(2)

  val ripples: List<Ripple> get() = liveRipples
  val holds: List<Hold> get() = liveHolds

  val isActive: Boolean get() = liveRipples.isNotEmpty() || liveHolds.isNotEmpty()

  /** A click was sent at [at]: one ripple from [now]. */
  fun tap(at: MirrorGeometry.Point, now: Long) {
    liveRipples += Ripple(at, ClickKind.PRIMARY, now, now + rippleLength)
  }

  /** A secondary click was sent at [at]: a distinct ripple, doubled when animated. */
  fun secondaryTap(at: MirrorGeometry.Point, now: Long) {
    liveRipples += Ripple(at, ClickKind.SECONDARY, now, now + rippleLength)
    if (animationsEnabled) {
      val second = now + secondaryDelay
      liveRipples += Ripple(at, ClickKind.SECONDARY, second, second + rippleLength)
    }
  }

  /** The press became a real down at [at]: the ring replaces any older one. */
  fun beginHold(at: MirrorGeometry.Point, now: Long) {
    endHold(now)
    liveHolds += Hold(at, now)
  }

  /** The press turned into a drag: the ring tightens into a dot that follows the finger. */
  fun beginDrag(now: Long) {
    currentHold?.drag(now)
  }

  fun moveHold(at: MirrorGeometry.Point) {
    currentHold?.move(at)
  }

  fun endHold(now: Long) {
    currentHold?.end(now)
  }

  /** Stop, detach, lost control or a source change: nothing of the old picture survives. */
  fun clear() {
    liveRipples.clear()
    liveHolds.clear()
  }

  /** Expires finished marks; call once per frame before reading them. */
  fun tick(now: Long) {
    liveRipples.removeAll { now >= it.end }
    liveHolds.removeAll { hold -> hold.endAt?.let { now >= it + holdFade } == true }
  }

  private val currentHold: Hold? get() = liveHolds.lastOrNull { it.endAt == null }
}
