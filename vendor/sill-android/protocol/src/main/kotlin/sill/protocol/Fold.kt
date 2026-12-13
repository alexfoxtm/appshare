package sill.protocol

/**
 * Where the picture sits on a foldable. Half open with a horizontal hinge (Galaxy Fold tabletop):
 * the picture is above the hinge. A vertical hinge (book): the picture takes the larger side.
 * Flat, or the cover with no hinge in this window, uses the whole window.
 * A continuous crease (`occludes` false) also uses the whole window: no empty half and no trackpad band.
 * Nothing is placed on a hinge that occludes. The other pane stays empty unless Trackpad is turned on.
 * The viewport is the usable picture, in dp, held to what a host accepts.
 */
enum class FoldPose { FULL, TABLETOP, BOOK }

data class HingeBand(
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val vertical: Boolean,
    val halfOpen: Boolean,
    /** False for a continuous crease that does not hide content. The picture stays one pane. */
    val occludes: Boolean = true,
    val separating: Boolean = occludes || halfOpen,
)

data class PixelRect(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    val width: Int get() = (right - left).coerceAtLeast(0)
    val height: Int get() = (bottom - top).coerceAtLeast(0)
    fun contains(x: Int, y: Int) = x >= left && x < right && y >= top && y < bottom
}

data class FoldLayout(val pose: FoldPose, val picture: PixelRect, val controls: PixelRect?) {
    /** Visible parts of the physical panes, including when the IME completely covers one side. */
    fun clearPanes(bounds: PixelRect): List<PixelRect> {
        if (bounds.width == 0 || bounds.height == 0) return emptyList()
        if (pose == FoldPose.FULL) return listOf(bounds)
        return listOfNotNull(picture, controls).mapNotNull { pane ->
            val clipped = PixelRect(maxOf(bounds.left, pane.left), maxOf(bounds.top, pane.top),
                minOf(bounds.right, pane.right), minOf(bounds.bottom, pane.bottom))
            clipped.takeIf { it.width > 0 && it.height > 0 }
        }
    }

    fun largestPane(bounds: PixelRect): PixelRect = clearPanes(bounds)
        .maxByOrNull { it.width.toLong() * it.height } ?: PixelRect(bounds.left, bounds.top, bounds.left, bounds.top)
}

object FoldPosture {
    private const val MIN_PANE = 48

    fun layout(width: Int, height: Int, hinge: HingeBand?, directTouch: Boolean = false): FoldLayout {
        val full = FoldLayout(FoldPose.FULL, PixelRect(0, 0, width.coerceAtLeast(0), height.coerceAtLeast(0)), null)
        if (width < MIN_PANE || height < MIN_PANE) return full
        if (hinge == null) return full
        val divide = hinge.occludes || (!directTouch && hinge.separating)
        if (!divide) return full
        return if (hinge.vertical) book(width, height, hinge) else tabletop(width, height, hinge)
    }

    private fun tabletop(width: Int, height: Int, hinge: HingeBand): FoldLayout {
        val full = FoldLayout(FoldPose.FULL, PixelRect(0, 0, width, height), null)
        val picBottom = hinge.top.coerceIn(0, height)
        val ctrlTop = hinge.bottom.coerceIn(0, height)
        if (picBottom < MIN_PANE || height - ctrlTop < MIN_PANE || ctrlTop < picBottom) return full
        return FoldLayout(
            FoldPose.TABLETOP,
            PixelRect(0, 0, width, picBottom),
            PixelRect(0, ctrlTop, width, height),
        )
    }

    private fun book(width: Int, height: Int, hinge: HingeBand): FoldLayout {
        val full = FoldLayout(FoldPose.FULL, PixelRect(0, 0, width, height), null)
        val hingeLeft = hinge.left.coerceIn(0, width)
        val hingeRight = hinge.right.coerceIn(hingeLeft, width)
        val leftW = hingeLeft
        val rightW = width - hingeRight
        if (leftW < MIN_PANE && rightW < MIN_PANE) return full
        val pictureOnLeft = leftW >= rightW
        val picture = if (pictureOnLeft) PixelRect(0, 0, hingeLeft, height) else PixelRect(hingeRight, 0, width, height)
        val controls = if (pictureOnLeft) PixelRect(hingeRight, 0, width, height) else PixelRect(0, 0, hingeLeft, height)
        if (picture.width < MIN_PANE) return full
        return FoldLayout(FoldPose.BOOK, picture, controls.takeIf { it.width >= MIN_PANE })
    }

    /** The picture's size in dp, or null when it has not been measured. Sides are held to 1…16384. */
    fun viewportDp(picture: PixelRect, density: Float): Pair<Double, Double>? {
        if (density <= 0f || picture.width <= 0 || picture.height <= 0) return null
        return ViewportSize.held(picture.width / density.toDouble(), picture.height / density.toDouble())
    }
}

object ViewportSize {
    fun held(width: Double, height: Double): Pair<Double, Double>? {
        if (!width.isFinite() || !height.isFinite() || width <= 0.0 || height <= 0.0) return null
        return width.coerceIn(1.0, 16384.0) to height.coerceIn(1.0, 16384.0)
    }
}

/** Width of the pane a control is measured in, not the whole display. */
object WindowBand {
    const val MEDIUM_DP = 600
    const val EXPANDED_DP = 840

    enum class WidthClass { COMPACT, MEDIUM, EXPANDED }

    fun widthClass(widthDp: Int): WidthClass = when {
        widthDp >= EXPANDED_DP -> WidthClass.EXPANDED
        widthDp >= MEDIUM_DP -> WidthClass.MEDIUM
        else -> WidthClass.COMPACT
    }
}

/**
 * List beside detail when the measured pane is at least medium width and tall enough
 * that a landscape cover (short side under this height) stays one column.
 */
object PickerArrangement {
    const val MIN_HEIGHT_DP = 480

    fun beside(widthDp: Int, heightDp: Int): Boolean =
        widthDp >= WindowBand.MEDIUM_DP && heightDp >= MIN_HEIGHT_DP
}
