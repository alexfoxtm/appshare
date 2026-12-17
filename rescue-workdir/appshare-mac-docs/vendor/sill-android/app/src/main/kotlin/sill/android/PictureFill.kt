package sill.android

import sill.protocol.PixelRect
import kotlin.math.max
import kotlin.math.min

/**
 * How Full Screen Mirror sizes the Mac's picture in its pane (owner, 2026-12-05: "full screen share should use
 * full client screen without leaving black stripes"; "Make both with toggle").
 */
internal enum class PictureScale(val key: String) {
    /** The picture covers the pane and is cropped at two edges. Full Screen Mirror starts here. */
    FILL("fill"),
    /** The whole picture, with bars where the Mac's shape and the pane's differ. */
    FIT("fit");

    fun toggled() = if (this == FILL) FIT else FILL

    companion object {
        val DEFAULT = FILL

        /** The viewer's remembered choice, or the default. */
        fun of(saved: String?) = entries.firstOrNull { it.key == saved } ?: DEFAULT
    }
}

/** A rectangle in view pixels, with fractions kept. */
internal data class PictureBox(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top
    val centerX get() = (left + right) / 2
    val centerY get() = (top + bottom) / 2

    companion object {
        fun of(rect: PixelRect) = PictureBox(rect.left.toFloat(), rect.top.toFloat(), rect.right.toFloat(), rect.bottom.toFloat())
    }
}

/**
 * The picture's geometry in Fit and Fill. The zoom is over the scale's own base: 1 is the whole fitted picture in
 * Fit and the covering picture in Fill, and a pinch goes up to [MAX_ZOOM] times that. Pure, so the unit tests
 * call exactly what [StreamView] lays out.
 */
internal object PictureFill {
    const val MAX_ZOOM = 5f

    /**
     * A window share's zoom 1 is the whole window aspect-fitted in its slot, bars only where the shapes differ,
     * the same minimum as the iPhone's (StreamZoom.windowFitScale): a pinch out never stops at a cover that
     * crops it. Full Screen Mirror keeps the viewer's own Fill or Fit.
     */
    val windowShareScale = PictureScale.FIT

    /** The video fitted inside [room], centred. Empty when either size is unknown. */
    fun fitted(room: PictureBox, videoW: Int, videoH: Int): PictureBox {
        if (room.width <= 0f || room.height <= 0f || videoW <= 0 || videoH <= 0) {
            return PictureBox(room.centerX, room.centerY, room.centerX, room.centerY)
        }
        val s = min(room.width / videoW, room.height / videoH)
        val w = videoW * s
        val h = videoH * s
        return PictureBox(room.centerX - w / 2, room.centerY - h / 2, room.centerX + w / 2, room.centerY + h / 2)
    }

    /** How much the fitted picture grows before it covers [room] on both axes. 1 when nothing is known. */
    fun coverZoom(room: PictureBox, videoW: Int, videoH: Int): Float {
        val fit = fitted(room, videoW, videoH)
        if (fit.width <= 0f || fit.height <= 0f) return 1f
        return max(1f, max(room.width / fit.width, room.height / fit.height))
    }

    /** The picture at zoom 1 in [scale]: fitted, then grown about the room's centre until it covers in Fill. */
    fun base(room: PictureBox, videoW: Int, videoH: Int, scale: PictureScale): PictureBox {
        val fit = fitted(room, videoW, videoH)
        if (scale == PictureScale.FIT) return fit
        val k = coverZoom(room, videoW, videoH)
        val w = fit.width * k
        val h = fit.height * k
        return PictureBox(fit.centerX - w / 2, fit.centerY - h / 2, fit.centerX + w / 2, fit.centerY + h / 2)
    }

    /** The base times [zoom], its centre moved by the pan. */
    fun frame(room: PictureBox, videoW: Int, videoH: Int, scale: PictureScale,
              zoom: Float, panX: Float, panY: Float): PixelRect {
        val b = base(room, videoW, videoH, scale)
        val w = b.width * zoom
        val h = b.height * zoom
        val cx = b.centerX + panX
        val cy = b.centerY + panY
        return PixelRect((cx - w / 2).toInt(), (cy - h / 2).toInt(), (cx + w / 2).toInt(), (cy + h / 2).toInt())
    }

    /**
     * The pan kept so the picture never shows black inside [bounds]: on an axis where the picture is larger it
     * covers [bounds], on an axis where it is smaller it is centred on [bounds].
     */
    fun clampPan(room: PictureBox, bounds: PictureBox, videoW: Int, videoH: Int, scale: PictureScale,
                 zoom: Float, panX: Float, panY: Float): Pair<Float, Float> {
        val b = base(room, videoW, videoH, scale)
        val w = b.width * zoom
        val h = b.height * zoom
        val maxX = max(0f, (w - bounds.width) / 2)
        val maxY = max(0f, (h - bounds.height) / 2)
        val baseX = bounds.centerX - b.centerX
        val baseY = bounds.centerY - b.centerY
        return ((panX - baseX).coerceIn(-maxX, maxX) + baseX) to ((panY - baseY).coerceIn(-maxY, maxY) + baseY)
    }

    /** The zoom a pinch asks for, kept to the scale's range. */
    fun clampZoom(zoom: Float): Float = if (zoom.isFinite()) zoom.coerceIn(1f, MAX_ZOOM) else 1f
}
