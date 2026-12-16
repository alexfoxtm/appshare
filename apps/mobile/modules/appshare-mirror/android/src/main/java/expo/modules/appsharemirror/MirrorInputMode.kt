package expo.modules.appsharemirror

import kotlin.math.hypot
import kotlin.math.min

/**
 * The named ways touches become Mac input. Both modes speak the existing kind
 * 8 absolute-pointer protocol: Direct Touch maps the finger itself, Touchpad
 * moves a cursor with relative finger travel. This file is pure (no view, no
 * session) so the gating and the pointer math are testable on the JVM.
 *
 * Touchpad is offered only while this connection holds an armed control grant
 * for a full-display picture. A single window v2 admits no continuous
 * movement, and a view-only share holds no grant at all, so both keep Direct
 * Touch. Selecting a mode never grants control.
 */
object MirrorInputMode {
  const val DIRECT_TOUCH = "directTouch"
  const val TOUCHPAD = "touchpad"

  /** Modes this native implementation can interpret. */
  val supported: List<String> = listOf(DIRECT_TOUCH, TOUCHPAD)

  /** Unknown or malformed names fall back to the default, never a new mode. */
  fun parse(value: String?): String = if (value == TOUCHPAD) TOUCHPAD else DIRECT_TOUCH

  fun available(armed: Boolean, singleWindow: Boolean): List<String> =
    if (armed && !singleWindow) supported else listOf(DIRECT_TOUCH)

  fun effective(requested: String?, armed: Boolean, singleWindow: Boolean): String =
    if (parse(requested) == TOUCHPAD && available(armed, singleWindow).contains(TOUCHPAD)) TOUCHPAD
    else DIRECT_TOUCH

  /** The effective-mode snapshot the module returns to JavaScript. */
  fun snapshot(requested: String?, armed: Boolean, singleWindow: Boolean): Map<String, Any> = mapOf(
    "mode" to effective(requested, armed, singleWindow),
    "requested" to parse(requested),
    "available" to available(armed, singleWindow),
  )
}

/** One thing the Touchpad interpreter asks the existing pointer writer to send. */
sealed class MirrorTrackpadEvent {
  data class Pointer(
    val action: String, val fraction: MirrorGeometry.Point, val tap: Boolean = false,
  ) : MirrorTrackpadEvent()
  data class Scroll(val x: Double, val y: Double, val dx: Double, val dy: Double) : MirrorTrackpadEvent()
}

/** Only hover crosses a frame boundary. A click or wheel sample supersedes it. */
internal class MirrorHardwarePointer<L : Any> {
  private var pending: Pair<L, MirrorGeometry.Point>? = null

  fun cancel() { pending = null }

  fun sample(
    lease: L?, direct: Boolean, raw: MirrorGeometry.Point?,
    picture: MirrorGeometry.Size, secondary: Boolean = false, wheelEnd: MirrorGeometry.Point? = null,
  ): List<MirrorTrackpadEvent> {
    cancel()
    if (lease == null || raw == null || !MirrorGeometry.isInsideFrame(raw)) return emptyList()
    val at = MirrorGeometry.clampToFrame(raw, picture)
    if (secondary) return listOf(
      MirrorTrackpadEvent.Pointer("rightDown", at), MirrorTrackpadEvent.Pointer("rightUp", at),
    )
    if (wheelEnd != null) {
      val dx = wheelEnd.x - raw.x
      val dy = wheelEnd.y - raw.y
      if (!dx.isFinite() || !dy.isFinite() || (dx == 0.0 && dy == 0.0)) return emptyList()
      return listOf(MirrorTrackpadEvent.Scroll(at.x, at.y, dx, dy))
    }
    if (direct) pending = lease to at
    return emptyList()
  }

  val hasHover get() = pending != null

  fun take(lease: L?): MirrorGeometry.Point? {
    val sample = pending
    cancel()
    return sample?.second?.takeIf { sample.first === lease }
  }
}

/**
 * The relative cursor over one mirror picture, in frame fractions.
 *
 * Reference for the travel and clamping: Sill's Trackpad, Apache-2.0 (Sill
 * for Android, Copyright 2026 Rahim Nathwani; the wire protocol is Sill's,
 * Copyright 2026 Noah Saffer). This is an independent Kotlin implementation
 * for this module, not a copy: a full-frame finger travel moves the cursor
 * [TRAVEL] frames, a faster stroke gains at most [MAX_ACCELERATION], and the
 * cursor is clamped to the last interior pixel of the picture.
 *
 * The interpreter owns only the cursor and the gesture bookkeeping. It returns
 * the pointer/scroll events; the view sends them under the lease it captured.
 * Every `leftDown` it emits is balanced by exactly one `leftUp` from [end],
 * [cancel] or [secondDown].
 */
class MirrorTrackpadInterpreter {
  companion object {
    /** Cursor frames per finger frame at rest. */
    const val TRAVEL = 1.25
    /** Modest velocity boost ceiling: never more than this times the travel. */
    const val MAX_ACCELERATION = 1.5
    /** Finger speed (frames per second) that reaches the full modest boost. */
    const val ACCELERATION_SPEED = 2.0
    /** Finger travel (frames) below which a stroke is still a tap. */
    const val TAP_SLOP = 0.01
    /** Two fingers must lift within this window to be a secondary click. */
    const val TAP_WINDOW_SECONDS = 0.35
    /** Floor for a delta time, so a coalesced timestamp cannot spike the boost. */
    const val MIN_INTERVAL = 1.0 / 240.0
  }

  var cursor: MirrorGeometry.Point? = null
    private set

  fun mouseReleased(at: MirrorGeometry.Point) {
    cursor = at
  }

  private var lastPoint: MirrorGeometry.Point? = null
  /** Where this stroke first touched: slop is measured from here, never per sample. */
  private var startPoint: MirrorGeometry.Point? = null
  private var lastTime = 0.0
  private var moved = false
  private var pressed = false
  private var lastSent: MirrorGeometry.Point? = null

  private var twoActive = false
  private var twoLast: MirrorGeometry.Point? = null
  private var twoMoved = false
  private var twoStart = 0.0
  private var twoLifted = false
  /** Each finger's own first contact, so opposite drifts still count as movement. */
  private var twoFirstStart: MirrorGeometry.Point? = null
  private var twoSecondStart: MirrorGeometry.Point? = null

  /** Forget the cursor: a new picture, mode or authority owns new coordinates. */
  fun reset(): List<MirrorTrackpadEvent> {
    val events = cancel()
    cursor = null
    return events
  }

  /** One finger landed. Seeds the cursor once, from the first valid point. */
  fun begin(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double,
  ): List<MirrorTrackpadEvent> {
    val events = balance()
    seed(raw, picture)
    lastPoint = raw
    startPoint = raw
    lastTime = time
    moved = false
    pressed = false
    twoActive = false
    twoMoved = false
    twoLifted = false
    twoLast = null
    twoFirstStart = null
    twoSecondStart = null
    return events
  }

  /** The one finger moved: travel the cursor, or drag it while pressed. */
  fun move(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double,
  ): List<MirrorTrackpadEvent> {
    if (twoActive || raw == null) return emptyList()
    val previous = lastPoint ?: raw
    lastPoint = raw
    val delta = MirrorGeometry.Point(raw.x - previous.x, raw.y - previous.y)
    val dt = (time - lastTime).coerceAtLeast(MIN_INTERVAL)
    lastTime = time
    // A run of small samples must not stay a tap: compare the whole travel.
    if (crossed(startPoint, raw)) moved = true
    if (startPoint == null) startPoint = raw
    val from = cursor ?: clamp(raw, picture).also { cursor = it }
    val speed = hypot(delta.x, delta.y) / dt
    val scale = TRAVEL * boost(speed)
    val scaled = MirrorGeometry.Point(
      from.x + delta.x * scale,
      from.y + delta.y * scale,
    )
    val next = clamp(scaled, picture)
    cursor = next
    if (next == from) return emptyList()
    if (pressed) lastSent = next
    return listOf(MirrorTrackpadEvent.Pointer("move", next))
  }

  /** The hold timer fired: a stationary finger becomes a drag press. */
  fun hold(picture: MirrorGeometry.Size?): List<MirrorTrackpadEvent> {
    if (twoActive || pressed || moved) return emptyList()
    if (lastPoint == null) return emptyList()
    val at = cursor ?: return emptyList()
    pressed = true
    lastSent = at
    return listOf(MirrorTrackpadEvent.Pointer("leftDown", at))
  }

  /** The last finger lifted: finish a drag or send a tap, then keep the cursor. */
  fun end(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double,
  ): List<MirrorTrackpadEvent> {
    if (twoActive) return endTwoFinger(time)
    val events = mutableListOf<MirrorTrackpadEvent>()
    // The lift is a sample too: a stroke that only moved there is not a tap.
    if (raw != null) {
      seed(raw, picture)
      if (crossed(startPoint, raw)) moved = true
    }
    val at = cursor
    if (pressed) {
      if (at != null) {
        events += MirrorTrackpadEvent.Pointer("leftUp", at)
        lastSent = null
      }
      pressed = false
    } else if (!moved && at != null) {
      events += MirrorTrackpadEvent.Pointer("leftDown", at)
      events += MirrorTrackpadEvent.Pointer("leftUp", at, tap = true)
    }
    lastPoint = null
    startPoint = null
    moved = false
    return events
  }

  /**
   * A second finger landed: balance a drag, drop a pending tap, start scroll.
   * Both fingers are passed so each one's own travel from its own start can
   * disqualify the tap; the midpoint still drives the scroll.
   */
  fun secondDown(
    first: MirrorGeometry.Point?, second: MirrorGeometry.Point?,
    picture: MirrorGeometry.Size?, time: Double,
  ): List<MirrorTrackpadEvent> {
    // A drag or slop already confirmed by the first finger stays confirmed:
    // a second finger must not turn it into a secondary click.
    val confirmed = moved || pressed
    val firstStart = startPoint ?: first
    val events = balance()
    val mid = midpoint(first, second)
    lastPoint = null
    moved = false
    twoActive = true
    twoLast = mid
    twoMoved = confirmed
    twoStart = time
    twoLifted = false
    twoFirstStart = firstStart
    twoSecondStart = second
    if (mid != null) seed(mid, picture)
    return events
  }

  /** Two fingers moved: the midpoint travels, the cursor stays. */
  fun secondMove(first: MirrorGeometry.Point?, second: MirrorGeometry.Point?): List<MirrorTrackpadEvent> {
    if (!twoActive || twoLifted) return emptyList()
    val mid = midpoint(first, second) ?: return emptyList()
    val previous = twoLast ?: mid
    twoLast = mid
    val dx = mid.x - previous.x
    val dy = mid.y - previous.y
    if (crossed(twoFirstStart, first) || crossed(twoSecondStart, second)) twoMoved = true
    if (twoFirstStart == null) twoFirstStart = first
    if (twoSecondStart == null) twoSecondStart = second
    if (!twoMoved || (dx == 0.0 && dy == 0.0)) return emptyList()
    val at = cursor ?: return emptyList()
    return listOf(MirrorTrackpadEvent.Scroll(at.x, at.y, dx, dy))
  }

  /** One of two fingers lifted: no reclassification, wait for the last. */
  fun partialLift() {
    if (twoActive) twoLifted = true
  }

  /** Drop the stroke; a pressed button is balanced exactly once. Cursor kept. */
  fun cancel(): List<MirrorTrackpadEvent> {
    val events = balance()
    lastPoint = null
    startPoint = null
    moved = false
    twoActive = false
    twoLast = null
    twoMoved = false
    twoLifted = false
    twoFirstStart = null
    twoSecondStart = null
    return events
  }

  private fun endTwoFinger(time: Double): List<MirrorTrackpadEvent> {
    val at = cursor
    val events = mutableListOf<MirrorTrackpadEvent>()
    if (!twoMoved && at != null && time - twoStart <= TAP_WINDOW_SECONDS) {
      events += MirrorTrackpadEvent.Pointer("rightDown", at)
      events += MirrorTrackpadEvent.Pointer("rightUp", at)
    }
    twoActive = false
    twoLast = null
    twoMoved = false
    twoLifted = false
    twoFirstStart = null
    twoSecondStart = null
    lastPoint = null
    return events
  }

  /** Cumulative travel from the gesture start, never one sample's delta. */
  private fun crossed(start: MirrorGeometry.Point?, current: MirrorGeometry.Point?): Boolean {
    if (start == null || current == null) return false
    return hypot(current.x - start.x, current.y - start.y) > TAP_SLOP
  }

  private fun midpoint(first: MirrorGeometry.Point?, second: MirrorGeometry.Point?): MirrorGeometry.Point? {
    if (first == null || second == null) return null
    return MirrorGeometry.Point((first.x + second.x) / 2, (first.y + second.y) / 2)
  }

  private fun balance(): List<MirrorTrackpadEvent> {
    if (!pressed) return emptyList()
    pressed = false
    val at = lastSent ?: cursor ?: return emptyList()
    lastSent = null
    return listOf(MirrorTrackpadEvent.Pointer("leftUp", at))
  }

  private fun seed(raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?) {
    if (cursor != null || raw == null) return
    cursor = clamp(raw, picture)
  }

  private fun boost(speed: Double): Double {
    if (!speed.isFinite()) return 1.0
    return 1.0 + (MAX_ACCELERATION - 1.0) * min(1.0, speed / ACCELERATION_SPEED)
  }

  private fun clamp(
    point: MirrorGeometry.Point, picture: MirrorGeometry.Size?,
  ): MirrorGeometry.Point = MirrorGeometry.Point(
    x = point.x.coerceIn(0.0, limit(picture?.width)),
    y = point.y.coerceIn(0.0, limit(picture?.height)),
  )

  /** The last interior pixel's fraction; the host indexes pixels by fraction. */
  private fun limit(pixels: Double?): Double =
    if (pixels == null) MirrorGeometry.LAST_INTERIOR else MirrorGeometry.interiorLimit(pixels)
}

/**
 * The mode-change fence in front of one connection's ordered input queue.
 *
 * Every input event takes a [Ticket] when it is submitted and is checked
 * again when it is about to reach the wire. A mode change bumps the
 * generation of mode-dependent events (pointer and scroll), so edges still
 * queued from the old mode are dropped instead of arriving late. Keys and
 * text are not mode-dependent: they keep their ticket across the fence, so a
 * held key's up is never discarded. A button that already reached the wire
 * is never stranded: [modeChanged] yields it exactly once, and its release
 * is the only old-mode event still admitted.
 */
class MirrorInputFence<P> {
  enum class Kind { DOWN, UP, OTHER }

  class Ticket<P> internal constructor(
    internal val generation: Long,
    internal val kind: Kind,
    internal val key: String,
    internal val press: P?,
    internal val release: Boolean,
    internal val modeDependent: Boolean,
  )

  private var generation = 0L
  private val held = LinkedHashMap<String, P>()
  private val releasing = HashSet<String>()

  fun submit(
    kind: Kind, key: String = "", press: P? = null, modeDependent: Boolean = true,
  ): Ticket<P> = Ticket(generation, kind, key, press, release = false, modeDependent)

  /** The fence's own up for a press [modeChanged] returned. */
  fun releaseTicket(key: String, press: P): Ticket<P> =
    Ticket(generation, Kind.UP, key, press, release = true, modeDependent = false)

  /**
   * The commit check. False drops the event: a stale queued edge of a
   * mode-dependent event, or an up whose down never reached the wire or is
   * already released here.
   */
  fun admits(ticket: Ticket<P>): Boolean = when {
    ticket.release -> held[ticket.key] == ticket.press
    ticket.modeDependent && ticket.generation != generation -> false
    ticket.kind == Kind.UP -> held[ticket.key] == ticket.press && ticket.key !in releasing
    else -> true
  }

  /** The event reached the wire. */
  fun delivered(ticket: Ticket<P>) {
    when (ticket.kind) {
      Kind.DOWN -> if (ticket.press != null && ticket.key.isNotEmpty()) {
        held[ticket.key] = ticket.press
        releasing.remove(ticket.key)
      }
      Kind.UP -> if (held[ticket.key] == ticket.press) {
        held.remove(ticket.key)
        releasing.remove(ticket.key)
      }
      Kind.OTHER -> Unit
    }
  }

  /** A mode change: drop what is queued, return every press still owed an up. */
  fun modeChanged(): List<Pair<String, P>> {
    generation += 1
    val owed = ArrayList<Pair<String, P>>(held.size)
    for ((key, press) in held) if (releasing.add(key)) owed += key to press
    return owed
  }

  /** A new connection: nothing from the old one may be released into it. */
  fun reset() {
    generation = 0
    held.clear()
    releasing.clear()
  }
}
