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

/** The preview rail and the space it borrows or reserves from the desktop pane. */
internal data class MirrorPreviewLayout(val rail: PixelRect, val pictureInset: Int, val pictureShift: Int)

/** The rendered frame and the part of it exposed by the picture slot, in view pixels. */
internal data class StreamPicture(val frame: PixelRect, val visible: PixelRect) {
    fun contains(x: Float, y: Float) =
        x >= visible.left && x < visible.right && y >= visible.top && y < visible.bottom

    /** The rail uses the upper letterbox, borrowing from the lower one only at fit. */
    fun previewRailPlacement(slot: PixelRect, width: Int, height: Int, inset: Int, gap: Int,
                             canShift: Boolean): Pair<PixelRect, Int>? {
        val left = slot.left + inset
        val right = slot.right - inset
        if (right - left < width || visible.width == 0 || visible.height == 0) return null
        val shift = (slot.top + 2 * gap + height - frame.top).coerceAtLeast(0)
        if (shift > 0 && (!canShift || shift > slot.bottom - frame.bottom)) return null
        val bottom = frame.top + shift - gap
        return PixelRect(left, bottom - height, right, bottom) to shift
    }

    fun previewRailLayout(slot: PixelRect, width: Int, height: Int, inset: Int, gap: Int,
                          minimumPictureHeight: Int, reuseLetterbox: Boolean): MirrorPreviewLayout? {
        if (reuseLetterbox) {
            previewRailPlacement(slot, width, height, inset, gap, canShift = true)?.let { (rail, shift) ->
                return MirrorPreviewLayout(rail.copy(top = slot.top, bottom = slot.top + height),
                    pictureInset = 0, pictureShift = shift)
            }
        }
        val rail = PixelRect(slot.left + inset, slot.top, slot.right - inset, slot.top + height)
        if (rail.width < width || slot.height - height < minimumPictureHeight) return null
        return MirrorPreviewLayout(rail, pictureInset = height, pictureShift = 0)
    }

    fun shiftDown(slot: PixelRect, offset: Int): StreamPicture = if (offset == 0) this else
        place(frame.copy(top = frame.top + offset, bottom = frame.bottom + offset), slot, false, null, 0)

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
