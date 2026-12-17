package sill.android

import sill.protocol.PixelRect
import kotlin.math.roundToInt

internal fun PixelRect.overlaps(other: PixelRect) =
    left < other.right && right > other.left && top < other.bottom && bottom > other.top

internal enum class PicturePanDirection(val label: String) {
    LEFT("Pan left"), RIGHT("Pan right"), UP("Pan up"), DOWN("Pan down");

    fun available(picture: StreamPicture, slot: PixelRect): Boolean {
        if (!picture.canPan(slot) || picture.visible.width == 0 || picture.visible.height == 0) return false
        return when (this) {
            LEFT -> picture.frame.width > slot.width && picture.frame.left < slot.left
            RIGHT -> picture.frame.width > slot.width && picture.frame.right > slot.right
            UP -> picture.frame.height > slot.height && picture.frame.top < slot.top
            DOWN -> picture.frame.height > slot.height && picture.frame.bottom > slot.bottom
        }
    }

    fun step(slot: PixelRect): Pair<Float, Float> = when (this) {
        LEFT -> slot.width * 0.8f to 0f
        RIGHT -> -slot.width * 0.8f to 0f
        UP -> 0f to slot.height * 0.8f
        DOWN -> 0f to -slot.height * 0.8f
    }
}

/** The corner a transient card takes over the picture, after the iPhone's ClipboardPolicy.Corner. */
internal enum class OverlayCorner { TOP_TRAILING, BOTTOM_TRAILING }

/**
 * Where the session's transient cards go over the picture. The iPhone puts the clipboard chip in the
 * panel's corner: under the bar at the top trailing corner sideways, and at the bottom trailing corner
 * while the bar holds the top (or held upright). StreamView lays the chip out with exactly this, and
 * the unit tests call it.
 */
internal object SessionOverlay {
    /** The clipboard chip's cap, in dp: the iPhone's 420 pt content width. */
    const val CHIP_MAX_DP = 420

    /** Sideways with no link line under the bar: the top corner. Otherwise the bottom one. */
    fun chipCorner(landscape: Boolean, linkLineShown: Boolean): OverlayCorner =
        if (landscape && !linkLineShown) OverlayCorner.TOP_TRAILING else OverlayCorner.BOTTOM_TRAILING

    private fun PixelRect.overlapsAcross(left: Int, right: Int) = this.left < right && this.right > left

    /**
     * The chip's rectangle in [pane], [gutter] in from the trailing edge (the leading one in RTL), in
     * [corner], at most [maxWidth] pixels wide and never over [top] or [bottom] when they share its
     * side. Null when no room is left. Neighbours stand [gap] away.
     */
    fun chip(
        pane: PixelRect,
        top: PixelRect?,
        bottom: PixelRect?,
        corner: OverlayCorner,
        measuredWidth: Int,
        measuredHeight: Int,
        gutter: Int,
        gap: Int,
        maxWidth: Int,
        rightToLeft: Boolean = false,
    ): PixelRect? {
        if (pane.width <= 0 || pane.height <= 0 || measuredWidth <= 0 || measuredHeight <= 0) return null
        val width = minOf(measuredWidth, maxWidth, pane.width - 2 * gutter)
        val height = minOf(measuredHeight, pane.height)
        if (width <= 0 || height <= 0) return null
        val left = if (rightToLeft) pane.left + gutter else pane.right - gutter - width
        val right = left + width
        val middle = pane.top + pane.height / 2
        fun obstacle(view: PixelRect?): PixelRect? = view?.takeIf { it.overlapsAcross(left, right) }
        return when (corner) {
            OverlayCorner.TOP_TRAILING -> {
                val below = obstacle(top)?.takeIf { it.bottom <= middle }?.bottom ?: pane.top
                val chipTop = maxOf(pane.top, below) + gap
                val chipBottom = chipTop + height
                if (chipBottom > pane.bottom) null else PixelRect(left, chipTop, right, chipBottom)
            }
            OverlayCorner.BOTTOM_TRAILING -> {
                val floor = minOf(pane.bottom,
                    obstacle(bottom)?.takeIf { it.top >= middle }?.top ?: pane.bottom)
                val chipBottom = floor - gap
                val chipTop = chipBottom - height
                if (chipTop < pane.top) null else PixelRect(left, chipTop, right, chipBottom)
            }
        }
    }
}

/** The rendered frame and the part of it exposed by the picture slot, in view pixels. */
internal data class StreamPicture(val frame: PixelRect, val visible: PixelRect) {
    fun contains(x: Float, y: Float) =
        x >= visible.left && x < visible.right && y >= visible.top && y < visible.bottom

    fun canPan(slot: PixelRect): Boolean =
        slot.width > 0 && slot.height > 0 && (frame.width > slot.width || frame.height > slot.height)

    fun panOffset(slot: PixelRect, dx: Float, dy: Float): Pair<Float, Float> {
        fun offset(at: Int, delta: Float, size: Int, low: Int, high: Int): Float =
            if (low >= high || size <= high - low) 0f else
                delta.coerceIn((high - size - at).toFloat(), (low - at).toFloat())
        return offset(frame.left, dx, frame.width, slot.left, slot.right) to
            offset(frame.top, dy, frame.height, slot.top, slot.bottom)
    }

    fun pan(slot: PixelRect, dx: Float, dy: Float): StreamPicture {
        val (x, y) = panOffset(slot, dx, dy)
        val left = frame.left + x.roundToInt()
        val top = frame.top + y.roundToInt()
        return place(PixelRect(left, top, left + frame.width, top + frame.height), slot, false, null, 0)
    }

    fun point(x: Float, y: Float, clamp: Boolean): Pair<Double, Double>? {
        if (visible.width == 0 || visible.height == 0 || (!clamp && !contains(x, y))) return null
        if (!x.isFinite() || !y.isFinite()) return null
        val px = x.toDouble().coerceIn(visible.left.toDouble(), visible.right.toDouble())
        val py = y.toDouble().coerceIn(visible.top.toDouble(), visible.bottom.toDouble())
        return (px - frame.left) / frame.width to (py - frame.top) / frame.height
    }

    companion object {
        /** The measured view and the IME can describe the same obscured pixels. */
        fun liveBottom(measuredHeight: Int, windowHeight: Int, systemBottom: Int, imeBottom: Int): Int =
            minOf(measuredHeight, windowHeight - maxOf(systemBottom, imeBottom))

        /** Chrome on a different side of a fold does not take any room from the picture. */
        fun usableSlot(pane: PixelRect, safe: PixelRect, bar: PixelRect, pad: PixelRect?, keys: PixelRect?): PixelRect {
            val left = maxOf(safe.left, pane.left)
            val top = maxOf(safe.top, pane.top, bar.takeIf(pane::overlaps)?.bottom ?: pane.top)
            val bottom = minOf(safe.bottom, pane.bottom, pad?.takeIf(pane::overlaps)?.top ?: pane.bottom,
                keys?.takeIf(pane::overlaps)?.top ?: pane.bottom)
            return PixelRect(left, top, minOf(safe.right, pane.right).coerceAtLeast(left), bottom.coerceAtLeast(top))
        }

        /** A terminal key strip at the pane's visible bottom, clear of any app bar in that pane. */
        fun terminalKeyStrip(pane: PixelRect, safe: PixelRect, bar: PixelRect?,
                             height: Int, target: Int, gap: Int): PixelRect? {
            val left = maxOf(safe.left, pane.left)
            val right = minOf(safe.right, pane.right)
            val bottom = minOf(safe.bottom, pane.bottom)
            val keyTop = bottom - height
            val barCut = bar?.takeIf(pane::overlaps)?.let { it.bottom + gap } ?: pane.top
            if (right - left < target || keyTop < maxOf(safe.top, pane.top, barCut)) return null
            return PixelRect(left, keyTop, right, bottom)
        }

        /** Shift only vertically when the keyboard covers the picture. A known caret takes
         * priority. Without one, reveal the bottom of a picture that is clipped by the keyboard.
         */
        fun place(base: PixelRect, slot: PixelRect, reveal: Boolean, anchorY: Double?, margin: Int): StreamPicture {
            var top = base.top
            if (reveal && base.height > 0 && slot.height > 0) {
                val bottomAligned = slot.bottom - base.height
                val first = minOf(slot.top, bottomAligned)
                val last = maxOf(slot.top, bottomAligned)
                if (anchorY != null) {
                    val inset = minOf(margin, (slot.height - 1) / 2)
                    val caret = base.top + (base.height * anchorY).toInt().coerceIn(0, base.height - 1)
                    val wanted = caret.coerceIn(slot.top + inset, slot.bottom - 1 - inset)
                    if (wanted != caret) top = (base.top + wanted - caret).coerceIn(first, last)
                } else if (base.bottom > slot.bottom) {
                    top = bottomAligned
                } else if (base.top < slot.top) {
                    top = slot.top.coerceIn(first, last)
                }
            }
            val frame = PixelRect(base.left, top, base.right, top + base.height)
            val visible = PixelRect(
                maxOf(frame.left, slot.left),
                maxOf(frame.top, slot.top),
                minOf(frame.right, slot.right),
                minOf(frame.bottom, slot.bottom),
            )
            return StreamPicture(frame, visible)
        }
    }
}
