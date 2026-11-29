package sill.protocol

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max

/**
 * Continuous scroll on one shared window when `WindowList.scopedScroll` is 1.
 *
 * Kind 8 `scroll` steps are fractions of the visible picture (or the trackpad's own span),
 * one step at a time, natural sign: positive dy follows a finger moving down. The anchor
 * stays the picture point where the stroke was recognized. `scrollGesture` brackets the
 * steps the same way a desktop finger scroll does. An older scoped host never takes this
 * path; [ScopedPointer.exactWindow] remains its page rule.
 *
 * With two fingers beyond [PictureStroke.classify]'s slop, a spacing change greater than the
 * centroid's travel is a pinch. Otherwise both fingers are moving together.
 */
object PictureScroll {
    const val GENERATION = 1

    /**
     * The share a scroll was aimed at. A difference means a queued kind 8 scroll must not
     * be written: launch, window, scope, lock, this generation, or either field grant.
     */
    data class Grant(
        val launchID: String?,
        val active: Source,
        val scoped: Boolean,
        val locked: Boolean,
        val scroll: Int?,
        val field: String?,
        val inline: String?,
    )

    fun grant(list: WindowList?): Grant = Grant(
        launchID = list?.launchID,
        active = list?.active ?: Source.None,
        scoped = list?.scopedWindow == true,
        locked = list?.locked == true,
        scroll = list?.scopedScroll,
        field = list?.scopedField,
        inline = list?.inlineField?.token,
    )

    fun stale(queued: Grant, latest: WindowList?): Boolean = queued != grant(latest)

    /** Editor receipts retire scrolls, but a pending tap still belongs to this picture. */
    fun cancelsTouch(queued: Grant, latest: WindowList?, pendingTap: Boolean): Boolean {
        val current = grant(latest)
        if (queued == current) return false
        if (!pendingTap) return true
        return queued.copy(field = null, inline = null) != current.copy(field = null, inline = null)
    }

    /** Unlocked scoped window whose host asked for continuous scroll. */
    fun offered(list: WindowList?): Boolean =
        list != null &&
            list.scopedWindow == true &&
            list.locked != true &&
            list.active is Source.Window &&
            list.scopedScroll == GENERATION

    fun traffic(event: Map<String, Any?>): Boolean =
        event.containsKey("scroll") || event.containsKey("scrollGesture")

    /**
     * Finger travel in pixels over the visible span, clamped to one span per step.
     * Null when there is nothing to send.
     */
    fun step(dxPx: Double, dyPx: Double, spanW: Double, spanH: Double): Pair<Double, Double>? {
        if (!dxPx.isFinite() || !dyPx.isFinite() || spanW <= 0.0 || spanH <= 0.0) return null
        val dx = (dxPx / spanW).takeIf { it.isFinite() }?.coerceIn(-1.0, 1.0) ?: return null
        val dy = (dyPx / spanH).takeIf { it.isFinite() }?.coerceIn(-1.0, 1.0) ?: return null
        if (dx == 0.0 && dy == 0.0) return null
        return dx to dy
    }

    /** One kind 8 scroll at a picture anchor. Fractions are this step only. */
    fun scroll(anchorX: Double, anchorY: Double, dx: Double, dy: Double): Map<String, Any?>? {
        val point = ScopedPointer.inside(anchorX, anchorY) ?: return null
        if (!dx.isFinite() || !dy.isFinite()) return null
        val cx = dx.coerceIn(-1.0, 1.0)
        val cy = dy.coerceIn(-1.0, 1.0)
        if (cx == 0.0 && cy == 0.0) return null
        return Input.scroll(point.first, point.second, cx, cy)
    }

    fun phase(phase: ScrollPhase, anchorX: Double, anchorY: Double): Map<String, Any?>? {
        val point = ScopedPointer.inside(anchorX, anchorY) ?: return null
        return Input.scrollGesture(phase, point.first, point.second)
    }

    /**
     * A continuous step or its phase bracket. Both axes, each component in [-1, 1],
     * anchor in the half-open unit square. Legacy page scrolls still use [ScopedPointer.exactWindow].
     */
    fun allowed(event: Map<String, Any?>): Boolean {
        if (event.containsKey("scroll") && event.containsKey("scrollGesture")) return false
        val gesture = event["scrollGesture"] as? Map<*, *>
        if (gesture != null) {
            val name = gesture["_0"] as? String ?: return false
            if (name != "began" && name != "ended" && name != "momentumBegan" && name != "momentumEnded") return false
            val x = number(gesture["x"]) ?: return false
            val y = number(gesture["y"]) ?: return false
            return x >= 0.0 && y >= 0.0 && x < 1.0 && y < 1.0
        }
        val scroll = event["scroll"] as? Map<*, *> ?: return false
        val x = number(scroll["x"]) ?: return false
        val y = number(scroll["y"]) ?: return false
        val dx = number(scroll["dx"]) ?: return false
        val dy = number(scroll["dy"]) ?: return false
        return x >= 0.0 && y >= 0.0 && x < 1.0 && y < 1.0 &&
            dx.isFinite() && dy.isFinite() && abs(dx) <= 1.0 && abs(dy) <= 1.0 &&
            (dx != 0.0 || dy != 0.0)
    }

    private fun number(value: Any?): Double? = when (value) {
        is Double -> value
        is Float -> value.toDouble()
        is Long -> value.toDouble()
        is Int -> value.toDouble()
        else -> null
    }
}

/**
 * Who a direct stroke on the picture belongs to. One finger past the slop scrolls.
 * Two fingers moving together can scroll the window or pan the local picture. When their spacing
 * changes more than they travel, they pinch. Once decided, the owner stays with the stroke
 * unless the viewer explicitly takes over with a three-finger pan.
 */
class PictureStroke {
    enum class Owner { NONE, OPEN, SCROLL, PAN, PINCH, SILENT }

    data class Lift(val last: Boolean, val owner: Owner)

    private class Finger(val x0: Double, val y0: Double, var x: Double, var y: Double)

    private val fingers = LinkedHashMap<Int, Finger>()
    var owner: Owner = Owner.NONE
        private set
    private var pairOrigin: Pair<Double, Double>? = null
    private var pairSpacing0 = 0.0
    private var lastX = 0.0
    private var lastY = 0.0

    /** True when this is at least the third finger, so the caller can pan locally or silence it. */
    fun down(id: Int, x: Double, y: Double): Boolean {
        if (fingers.containsKey(id)) {
            fingers[id]?.let { it.x = x; it.y = y }
            return false
        }
        if (owner == Owner.NONE) owner = Owner.OPEN
        fingers[id] = Finger(x, y, x, y)
        if (fingers.size == 1) {
            lastX = x
            lastY = y
        } else if (fingers.size == 2 && owner == Owner.OPEN) {
            val c = centroid()
            pairOrigin = c
            pairSpacing0 = spacing()
            lastX = c.first
            lastY = c.second
        } else if (owner == Owner.SCROLL) {
            val c = tracked()
            lastX = c.first
            lastY = c.second
        }
        return fingers.size >= 3
    }

    fun move(id: Int, x: Double, y: Double) {
        val finger = fingers[id] ?: return
        finger.x = x
        finger.y = y
    }

    fun classify(slop: Double, panTogether: Boolean = false): Owner {
        if (owner != Owner.OPEN) return owner
        if (fingers.size >= 3 || fingers.isEmpty()) return owner
        if (fingers.size == 1) {
            val finger = fingers.values.first()
            if (hypot(finger.x - finger.x0, finger.y - finger.y0) > slop) owner = Owner.SCROLL
            return owner
        }
        val origin = pairOrigin ?: return owner
        val center = centroid()
        val travel = hypot(center.first - origin.first, center.second - origin.second)
        val change = abs(spacing() - pairSpacing0)
        if (max(travel, change) <= slop) return owner
        owner = when {
            change > travel -> Owner.PINCH
            panTogether -> Owner.PAN
            else -> Owner.SCROLL
        }
        return owner
    }

    fun pan() {
        if (owner == Owner.SILENT) return
        owner = Owner.PAN
        val (x, y) = centroid()
        lastX = x
        lastY = y
    }

    /** Travel of the tracked point since the previous take. The first take includes the slop. */
    fun takeDelta(): Pair<Double, Double> {
        val now = tracked()
        val delta = (now.first - lastX) to (now.second - lastY)
        lastX = now.first
        lastY = now.second
        return delta
    }

    /** Picture point the scroll anchors to: the first finger, or the midpoint when the second landed. */
    fun anchorPoint(): Pair<Double, Double> {
        if (fingers.size >= 2) pairOrigin?.let { return it }
        val first = fingers.values.firstOrNull()
        return if (first != null) first.x0 to first.y0 else lastX to lastY
    }

    fun tracked(): Pair<Double, Double> =
        if (fingers.size >= 2) centroid()
        else fingers.values.firstOrNull()?.let { it.x to it.y } ?: (lastX to lastY)

    fun centroid(): Pair<Double, Double> {
        if (fingers.isEmpty()) return lastX to lastY
        var x = 0.0
        var y = 0.0
        for (finger in fingers.values) {
            x += finger.x
            y += finger.y
        }
        val n = fingers.size.toDouble()
        return x / n to y / n
    }

    fun spacing(): Double {
        if (fingers.size < 2) return 0.0
        val points = fingers.values.take(2).toList()
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    fun up(id: Int): Lift {
        if (fingers.remove(id) == null) return Lift(fingers.isEmpty(), owner)
        val ended = owner
        if (fingers.isEmpty()) {
            reset()
            return Lift(true, ended)
        }
        if (ended == Owner.SCROLL || ended == Owner.PAN || ended == Owner.OPEN) {
            val now = tracked()
            lastX = now.first
            lastY = now.second
        }
        return Lift(false, ended)
    }

    fun silence() {
        if (owner != Owner.NONE) owner = Owner.SILENT
    }

    fun reset() {
        fingers.clear()
        owner = Owner.NONE
        pairOrigin = null
        pairSpacing0 = 0.0
        lastX = 0.0
        lastY = 0.0
    }
}
