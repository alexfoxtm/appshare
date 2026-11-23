package sill.protocol

import kotlin.math.abs
import kotlin.math.min

/**
 * Pointer events the Mac applies inside one granted window.
 *
 * Motion, button-down, horizontal scroll, and scroll-gesture phases are dropped on that path.
 * A host with `WindowList.scopedScroll` 1 also accepts [PictureScroll] steps and phases.
 * What remains for every older host is an absolute `leftUp` or `rightUp`, or one vertical scroll, each in the
 * half-open unit square of the window. The local cursor is not a Mac cursor. Zoom, letterbox,
 * and a resized frame change which view pixel that square covers, and a point in the margin
 * is not a point in the window.
 */
object ScopedPointer {
    private const val EDGE = 1.0 - 1e-6

    data class Box(val left: Double, val top: Double, val right: Double, val bottom: Double) {
        val width: Double get() = right - left
        val height: Double get() = bottom - top
    }

    /** Keeps a cursor parked on the edge inside the range the Mac accepts. */
    fun inside(x: Double, y: Double): Pair<Double, Double>? {
        if (!x.isFinite() || !y.isFinite() || x < 0.0 || y < 0.0 || x > 1.0 || y > 1.0) return null
        return (if (x >= 1.0) EDGE else x) to (if (y >= 1.0) EDGE else y)
    }

    fun leftUp(x: Double, y: Double, fieldTap: String? = null, fieldTapScope: String? = null): Map<String, Any?>? =
        inside(x, y)?.let { (px, py) ->
            if (fieldTap == null && fieldTapScope == null) Input.pointer(PointerAction.LEFT_UP, px, py)
            else if (fieldTap != null && fieldTapScope != null && ScopedField.validToken(fieldTap) &&
                ScopedField.validToken(fieldTapScope)) mapOf("pointer" to linkedMapOf(
                "_0" to PointerAction.LEFT_UP.wire, "x" to px, "y" to py, "fieldTap" to fieldTap, "fieldTapScope" to fieldTapScope,
            )) else null
        }

    fun rightUp(x: Double, y: Double): Map<String, Any?>? =
        inside(x, y)?.let { (px, py) -> Input.pointer(PointerAction.RIGHT_UP, px, py) }

    fun verticalScroll(x: Double, y: Double, dy: Double): Map<String, Any?>? {
        val point = inside(x, y) ?: return null
        if (!dy.isFinite() || dy == 0.0) return null
        val clamped = dy.coerceIn(-1.0, 1.0)
        if (clamped == 0.0) return null
        return Input.scroll(point.first, point.second, 0.0, clamped)
    }

    /**
     * View pixel to window fraction through the picture's rectangle. The rectangle is the
     * letterboxed, zoomed, panned frame, so a margin and a point outside the zoomed picture
     * are not in the window.
     */
    fun framePoint(viewX: Double, viewY: Double, left: Double, top: Double, width: Double, height: Double): Pair<Double, Double>? {
        if (width <= 0.0 || height <= 0.0) return null
        if (viewX < left || viewY < top || viewX > left + width || viewY > top + height) return null
        return inside((viewX - left) / width, (viewY - top) / height)
    }

    /** Letterbox [frameW]×[frameH] in [room], then zoom about the fitted center and add pan. */
    fun videoBox(room: Box, frameW: Double, frameH: Double, zoom: Double, panX: Double, panY: Double): Box {
        if (room.width <= 0.0 || room.height <= 0.0 || frameW <= 0.0 || frameH <= 0.0 || zoom <= 0.0) {
            return Box(0.0, 0.0, 0.0, 0.0)
        }
        val scale = min(room.width / frameW, room.height / frameH)
        val fittedW = frameW * scale
        val fittedH = frameH * scale
        val fittedLeft = room.left + (room.width - fittedW) / 2.0
        val fittedTop = room.top + (room.height - fittedH) / 2.0
        val zoomedW = fittedW * zoom
        val zoomedH = fittedH * zoom
        val cx = fittedLeft + fittedW / 2.0 + panX
        val cy = fittedTop + fittedH / 2.0 + panY
        return Box(cx - zoomedW / 2.0, cy - zoomedH / 2.0, cx + zoomedW / 2.0, cy + zoomedH / 2.0)
    }

    /** One page of vertical scroll, or null when the gesture was sideways or empty. */
    fun page(dx: Double, dy: Double): Double? {
        if (!dx.isFinite() || !dy.isFinite() || dy == 0.0 || abs(dy) < abs(dx)) return null
        return if (dy > 0.0) 0.5 else -0.5
    }

    /**
     * Whether [event] may be sent while the Mac is showing one scoped window.
     * Text and keys stay under [HostScope.acceptsRemoteInput]. Pointer motion does not.
     */
    fun exactWindow(event: Map<String, Any?>): Boolean {
        if (event.containsKey("key") || event.containsKey("text")) return true
        val pointer = event["pointer"] as? Map<*, *>
        if (pointer != null) {
            val action = pointer["_0"]
            if (action != "leftUp" && action != "rightUp") return false
            val x = number(pointer["x"]) ?: return false
            val y = number(pointer["y"]) ?: return false
            return x >= 0.0 && y >= 0.0 && x < 1.0 && y < 1.0
        }
        val scroll = event["scroll"] as? Map<*, *> ?: return false
        val x = number(scroll["x"]) ?: return false
        val y = number(scroll["y"]) ?: return false
        val dx = number(scroll["dx"]) ?: return false
        val dy = number(scroll["dy"]) ?: return false
        return x >= 0.0 && y >= 0.0 && x < 1.0 && y < 1.0 &&
            dx == 0.0 && dy != 0.0 && abs(dy) <= 1.0 && abs(dy) >= abs(dx)
    }

    private fun number(value: Any?): Double? = when (value) {
        is Double -> value
        is Float -> value.toDouble()
        is Long -> value.toDouble()
        is Int -> value.toDouble()
        else -> null
    }
}
