package sill.protocol

import java.util.UUID
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.min

/**
 * A one-finger horizontal drag on the sidebar divider of the live Claude window.
 *
 * The paired hello says `scopedDivider` 1. The host then advertises the divider as
 * `WindowList.scopedDivider`: a lowercase UUID and a rectangle in fractions of that window's
 * picture. The phone hits that rectangle through the same letterboxed, zoomed, panned picture
 * it already uses for taps. A narrow strip gets a small padded hit, and the anchor sent on the
 * wire is clamped back into the real rectangle.
 *
 * Kind 205 carries the original anchor and the finger's cumulative horizontal travel as a
 * fraction of the zoomed picture width, in [-1, 1]. The host draws the Mac pointer and clamps
 * the split. This phone adds no confirmation and does not drag from the trackpad.
 */
object ScopedDivider {
    const val GENERATION = 1

    /** Claude for Mac. A helper or any other bundle is not this divider. */
    const val CLAUDE_BUNDLE = "com.anthropic.claudefordesktop"

    /** Wider than this is a pane, not a seam. */
    const val MAX_WIDTH = 0.20

    /** Shorter than this is a speck, not the sidebar seam. */
    const val MIN_HEIGHT = 0.25

    private const val MIN_EDGE = 1e-4
    private const val MAX_SLOP_PX = 12.0
    private const val MAX_SLOP_FRACTION = 0.04
    private const val EDGE = 1.0 - 1e-6

    data class Rect(
        val token: String,
        val x: Double,
        val y: Double,
        val width: Double,
        val height: Double,
    ) {
        val right: Double get() = x + width
        val bottom: Double get() = y + height

        fun contains(px: Double, py: Double): Boolean =
            px.isFinite() && py.isFinite() &&
                px + 1e-6 >= x && py + 1e-6 >= y &&
                px <= right + 1e-6 && py <= bottom + 1e-6
    }

    /**
     * What a queued kind 205 was aimed at. A different launch, window, token, or rectangle
     * must not receive it, and a lock or a non-Claude window clears it.
     */
    data class Grant(
        val launchID: String?,
        val windowId: Long,
        val token: String,
        val x: Double,
        val y: Double,
        val width: Double,
        val height: Double,
    ) {
        fun contains(px: Double, py: Double): Boolean = Rect(token, x, y, width, height).contains(px, py)
    }

    fun grant(list: WindowList?): Grant? {
        val rect = list?.scopedDivider ?: return null
        val window = list.active as? Source.Window ?: return null
        return Grant(list.launchID, window.id, rect.token, rect.x, rect.y, rect.width, rect.height)
    }

    fun stale(queued: Grant, latest: WindowList?): Boolean = queued != grant(latest)

    /**
     * The advertisement on a live unlocked Claude window, or null. A bad object does not
     * fail the rest of the window list.
     */
    fun advertised(
        windows: List<WindowInfo>,
        active: Source,
        scopedWindow: Boolean?,
        locked: Boolean?,
        raw: Map<String, Any?>?,
    ): Rect? {
        if (scopedWindow != true || locked == true || raw == null) return null
        val id = (active as? Source.Window)?.id ?: return null
        val window = windows.firstOrNull { it.id == id } ?: return null
        if (window.bundleID != CLAUDE_BUNDLE) return null
        return rect(raw)
    }

    /** Finite, inside the picture, and shaped like a vertical seam. */
    fun rect(raw: Map<String, Any?>): Rect? {
        val token = raw.str("token") ?: return null
        if (!ScopedField.validToken(token)) return null
        val x = raw.double("x") ?: return null
        val y = raw.double("y") ?: return null
        val width = raw.double("width") ?: return null
        val height = raw.double("height") ?: return null
        if (!inUnit(x, width) || !inUnit(y, height)) return null
        if (width < MIN_EDGE || width > MAX_WIDTH) return null
        if (height < MIN_HEIGHT || height > 1.0) return null
        return Rect(token, x, y, width, height)
    }

    /**
     * Kind 205. [x] and [y] are the original anchor. [delta] is cumulative horizontal travel
     * over the zoomed picture width. Begin requires a nonzero delta.
     */
    fun drag(
        token: String,
        stroke: String,
        phase: String,
        x: Double,
        y: Double,
        delta: Double,
    ): Map<String, Any?>? {
        if (!ScopedField.validToken(token) || !ScopedField.validToken(stroke)) return null
        if (phase != "begin" && phase != "move" && phase != "end" && phase != "cancel") return null
        if (!x.isFinite() || !y.isFinite() || x < 0.0 || y < 0.0 || x >= 1.0 || y >= 1.0) return null
        if (!delta.isFinite() || delta < -1.0 || delta > 1.0) return null
        if (phase == "begin" && delta == 0.0) return null
        return linkedMapOf(
            "token" to token,
            "stroke" to stroke,
            "phase" to phase,
            "x" to x,
            "y" to y,
            "delta" to delta,
        )
    }

    fun isDrag(event: Map<String, Any?>): Boolean =
        event["token"] is String && event["stroke"] is String && event["phase"] is String &&
            event.containsKey("delta") && event.containsKey("x") && event.containsKey("y") &&
            !event.containsKey("pointer") && !event.containsKey("scroll") &&
            !event.containsKey("scrollGesture") && !event.containsKey("text") && !event.containsKey("key")

    fun parseDrag(event: Map<String, Any?>): Map<String, Any?>? {
        if (!isDrag(event)) return null
        val token = event["token"] as? String ?: return null
        val stroke = event["stroke"] as? String ?: return null
        val phase = event["phase"] as? String ?: return null
        val x = number(event["x"]) ?: return null
        val y = number(event["y"]) ?: return null
        val delta = number(event["delta"]) ?: return null
        return drag(token, stroke, phase, x, y, delta)
    }

    /** Touch slop small enough that the seam does not swallow the panes beside it. */
    fun boundedSlop(requested: Double, videoWidth: Double): Double {
        if (!requested.isFinite() || requested <= 0.0 || !videoWidth.isFinite() || videoWidth <= 0.0) return 0.0
        return min(requested, min(MAX_SLOP_PX, videoWidth * MAX_SLOP_FRACTION))
    }

    fun hits(viewX: Double, viewY: Double, video: ScopedPointer.Box, rect: Rect, touchSlop: Double): Boolean {
        val bounds = viewBounds(video, rect) ?: return false
        val pad = boundedSlop(touchSlop, video.width)
        return viewX in (bounds.left - pad)..(bounds.right + pad) &&
            viewY in (bounds.top - pad)..(bounds.bottom + pad)
    }

    /**
     * The down point in picture fractions. A hit that only landed in the slop pad is pulled
     * onto the real rectangle.
     */
    fun anchor(viewX: Double, viewY: Double, video: ScopedPointer.Box, rect: Rect): Pair<Double, Double>? {
        if (video.width <= 0.0 || video.height <= 0.0) return null
        val nx = (viewX - video.left) / video.width
        val ny = (viewY - video.top) / video.height
        if (!nx.isFinite() || !ny.isFinite()) return null
        val cx = nx.coerceIn(rect.x, rect.right)
        val cy = ny.coerceIn(rect.y, rect.bottom)
        if (!rect.contains(cx, cy)) return null
        val px = if (cx >= 1.0) min(EDGE, rect.right) else cx
        val py = if (cy >= 1.0) min(EDGE, rect.bottom) else cy
        val parkedX = px.coerceIn(rect.x, min(rect.right, EDGE))
        val parkedY = py.coerceIn(rect.y, min(rect.bottom, EDGE))
        return ScopedPointer.inside(parkedX, parkedY)?.takeIf { rect.contains(it.first, it.second) }
    }

    /** Horizontal travel since the finger went down, as a fraction of the zoomed width. */
    fun delta(dxPx: Double, videoWidth: Double): Double? {
        if (!dxPx.isFinite() || !videoWidth.isFinite() || videoWidth <= 0.0) return null
        val value = dxPx / videoWidth
        if (!value.isFinite()) return null
        return value.coerceIn(-1.0, 1.0)
    }

    private fun viewBounds(video: ScopedPointer.Box, rect: Rect): ScopedPointer.Box? {
        if (video.width <= 0.0 || video.height <= 0.0) return null
        val left = video.left + rect.x * video.width
        val top = video.top + rect.y * video.height
        if (!left.isFinite() || !top.isFinite()) return null
        return ScopedPointer.Box(left, top, left + rect.width * video.width, top + rect.height * video.height)
    }

    private fun inUnit(origin: Double, span: Double): Boolean {
        if (!origin.isFinite() || !span.isFinite() || origin < 0.0 || span <= 0.0) return false
        val end = origin + span
        return end.isFinite() && end <= 1.0 + 1e-9
    }

    private fun number(value: Any?): Double? = when (value) {
        is Double -> value
        is Float -> value.toDouble()
        is Long -> value.toDouble()
        is Int -> value.toDouble()
        else -> null
    }
}

/** What one move of [ScopedDividerDrag] decided. */
sealed class DividerMotion {
    /** Still inside the slop. Scroll and clicks wait. */
    data object Waiting : DividerMotion()

    /** Not this divider. Scroll, pinch, and taps proceed. */
    data object Open : DividerMotion()

    /** One kind 205 body. */
    data class Send(val body: Map<String, Any?>) : DividerMotion()
}

/**
 * One finger on the advertised seam. Horizontal travel past the slop begins a drag.
 * Vertical travel leaves the finger to scroll. A second finger, a picture refit, or
 * [cancel] ends a drag that already began; [drop] forgets it when the grant is gone.
 */
class ScopedDividerDrag(
    private val freshStroke: () -> String = { UUID.randomUUID().toString() },
) {
    private enum class State { IDLE, ARMED, DRAGGING }

    /** True after begin until end, cancel, or drop. The picture must not also click. */
    var suppressClick: Boolean = false
        private set

    private var state = State.IDLE
    private var rect: ScopedDivider.Rect? = null
    private var downX = 0.0
    private var downY = 0.0
    private var anchorX = 0.0
    private var anchorY = 0.0
    private var slopPx = 0.0
    private var video = ScopedPointer.Box(0.0, 0.0, 0.0, 0.0)
    private var token = ""
    private var stroke = ""
    private var lastDelta = 0.0

    fun down(x: Double, y: Double, video: ScopedPointer.Box, list: WindowList?, touchSlop: Double) {
        reset()
        val grant = ScopedDivider.grant(list) ?: return
        val seam = list?.scopedDivider ?: return
        if (!ScopedDivider.hits(x, y, video, seam, touchSlop)) return
        val point = ScopedDivider.anchor(x, y, video, seam) ?: return
        state = State.ARMED
        rect = seam
        this.video = video
        downX = x
        downY = y
        anchorX = point.first
        anchorY = point.second
        slopPx = ScopedDivider.boundedSlop(touchSlop, video.width)
        token = grant.token
    }

    fun move(x: Double, y: Double, video: ScopedPointer.Box): DividerMotion {
        if (state == State.IDLE) return DividerMotion.Open
        if (!samePicture(video)) {
            val body = if (state == State.DRAGGING) message("cancel", lastDelta) else null
            reset()
            return if (body != null) DividerMotion.Send(body) else DividerMotion.Open
        }
        if (state == State.DRAGGING) {
            val travel = ScopedDivider.delta(x - downX, this.video.width) ?: return DividerMotion.Waiting
            lastDelta = travel
            val body = message("move", travel) ?: return DividerMotion.Waiting
            return DividerMotion.Send(body)
        }
        val dx = x - downX
        val dy = y - downY
        if (!dx.isFinite() || !dy.isFinite() || hypot(dx, dy) <= slopPx) return DividerMotion.Waiting
        if (abs(dx) <= abs(dy)) {
            reset()
            return DividerMotion.Open
        }
        val travel = ScopedDivider.delta(dx, this.video.width) ?: return DividerMotion.Waiting
        if (travel == 0.0) return DividerMotion.Waiting
        stroke = freshStroke()
        if (!ScopedField.validToken(stroke)) {
            reset()
            return DividerMotion.Open
        }
        lastDelta = travel
        state = State.DRAGGING
        suppressClick = true
        val body = message("begin", travel)
        if (body == null) {
            reset()
            return DividerMotion.Open
        }
        return DividerMotion.Send(body)
    }

    /** End when a drag began. Null when the finger never left the slop, so a tap may proceed. */
    fun up(x: Double, y: Double, video: ScopedPointer.Box): Map<String, Any?>? {
        if (state != State.DRAGGING) {
            reset()
            return null
        }
        if (!samePicture(video)) return cancel()
        val travel = ScopedDivider.delta(x - downX, this.video.width) ?: lastDelta
        val body = message("end", travel)
        reset()
        return body
    }

    /** A drag the picture is abandoning. Null when begin was never sent. */
    fun cancel(): Map<String, Any?>? {
        if (state != State.DRAGGING) {
            reset()
            return null
        }
        val body = message("cancel", lastDelta)
        reset()
        return body
    }

    /** The grant changed. Nothing is written onto the new window. */
    fun drop() = reset()

    /**
     * A second finger. After begin this cancels the drag. Before begin the finger is free
     * for a pinch or a scroll.
     */
    fun extraFinger(): Map<String, Any?>? {
        if (state != State.DRAGGING) {
            reset()
            return null
        }
        return cancel()
    }

    private fun message(phase: String, delta: Double): Map<String, Any?>? {
        val seam = rect ?: return null
        if (!seam.contains(anchorX, anchorY)) return null
        return ScopedDivider.drag(token, stroke, phase, anchorX, anchorY, delta)
    }

    private fun samePicture(next: ScopedPointer.Box): Boolean {
        if (next.width <= 0.0 || next.height <= 0.0) return false
        return abs(next.left - video.left) <= 0.5 && abs(next.top - video.top) <= 0.5 &&
            abs(next.right - video.right) <= 0.5 && abs(next.bottom - video.bottom) <= 0.5
    }

    private fun reset() {
        state = State.IDLE
        rect = null
        token = ""
        stroke = ""
        lastDelta = 0.0
        slopPx = 0.0
        suppressClick = false
    }
}
