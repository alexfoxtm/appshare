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
  data class Pointer(val action: String, val fraction: MirrorGeometry.Point) : MirrorTrackpadEvent()
  data class Scroll(val x: Double, val y: Double, val dx: Double, val dy: Double) : MirrorTrackpadEvent()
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
    private const val EDGE = 1e-9
  }

  var cursor: MirrorGeometry.Point? = null
    private set

  private var lastPoint: MirrorGeometry.Point? = null
  private var lastTime = 0.0
  private var moved = false
  private var pressed = false
  private var lastSent: MirrorGeometry.Point? = null

  private var twoActive = false
  private var twoLast: MirrorGeometry.Point? = null
  private var twoMoved = false
  private var twoStart = 0.0
  private var twoLifted = false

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
    lastTime = time
    moved = false
    pressed = false
    twoActive = false
    twoMoved = false
    twoLifted = false
    twoLast = null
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
    if (hypot(delta.x, delta.y) > TAP_SLOP) moved = true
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
    if (raw != null) seed(raw, picture)
    val at = cursor
    if (pressed) {
      if (at != null) {
        events += MirrorTrackpadEvent.Pointer("leftUp", at)
        lastSent = null
      }
      pressed = false
    } else if (!moved && at != null) {
      events += MirrorTrackpadEvent.Pointer("leftDown", at)
      events += MirrorTrackpadEvent.Pointer("leftUp", at)
    }
    lastPoint = null
    moved = false
    return events
  }

  /** A second finger landed: balance a drag, drop a pending tap, start scroll. */
  fun secondDown(
    mid: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double,
  ): List<MirrorTrackpadEvent> {
    val events = balance()
    lastPoint = null
    moved = false
    twoActive = true
    twoLast = mid
    twoMoved = false
    twoStart = time
    twoLifted = false
    if (mid != null) seed(mid, picture)
    return events
  }

  /** Two fingers moved: the midpoint travels, the cursor stays. */
  fun secondMove(mid: MirrorGeometry.Point?): List<MirrorTrackpadEvent> {
    if (!twoActive || twoLifted || mid == null) return emptyList()
    val previous = twoLast ?: mid
    twoLast = mid
    val dx = mid.x - previous.x
    val dy = mid.y - previous.y
    if (hypot(dx, dy) > TAP_SLOP) twoMoved = true
    if (!twoMoved) return emptyList()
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
    moved = false
    twoActive = false
    twoLast = null
    twoMoved = false
    twoLifted = false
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
    lastPoint = null
    return events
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
  private fun limit(pixels: Double?): Double {
    if (pixels == null || !pixels.isFinite() || pixels <= 0.0) return 1.0 - EDGE
    return min(1.0 - EDGE, (pixels - 0.5) / pixels).coerceAtLeast(0.0)
  }
}
