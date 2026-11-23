package sill.protocol

/**
 * Relative pointer, the on-screen trackpad's model (TrackpadView / PadCursor). The wire stays an
 * absolute fraction of the frame. A full swipe across the pad moves the pointer 1.25 frames; a
 * tall pad measures vertical travel against its width ÷ 1.6 so the extra height is room, not a
 * slower pointer. The cursor parks at the edges.
 */
object TrackpadMath {
    const val TRAVEL = 1.25

    fun verticalSpan(padWidth: Double, padHeight: Double): Double {
        if (padWidth <= 0.0 || padHeight <= 0.0) return 1.0
        return if (padHeight > padWidth) padWidth / 1.6 else padHeight
    }

    fun pointerDelta(dxPx: Double, dyPx: Double, padWidth: Double, padHeight: Double): Pair<Double, Double> {
        if (padWidth <= 0.0) return 0.0 to 0.0
        val ySpan = verticalSpan(padWidth, padHeight)
        return dxPx / padWidth * TRAVEL to dyPx / ySpan * TRAVEL
    }

    /** Scroll fractions at the cursor. The sign matches a finger on the picture: down is positive. */
    fun scrollDelta(dxPx: Double, dyPx: Double, padWidth: Double, padHeight: Double): Pair<Double, Double> {
        if (padWidth <= 0.0) return 0.0 to 0.0
        val ySpan = verticalSpan(padWidth, padHeight)
        return dxPx / padWidth to dyPx / ySpan
    }
}

class RelativeCursor(x0: Double = 0.5, y0: Double = 0.5) {
    var x: Double = x0.coerceIn(0.0, 1.0)
        private set
    var y: Double = y0.coerceIn(0.0, 1.0)
        private set

    fun move(dx: Double, dy: Double) {
        x = (x + dx).coerceIn(0.0, 1.0)
        y = (y + dy).coerceIn(0.0, 1.0)
    }

    fun reset() {
        x = 0.5
        y = 0.5
    }

    fun place(nx: Double, ny: Double) {
        x = nx.coerceIn(0.0, 1.0)
        y = ny.coerceIn(0.0, 1.0)
    }

    val position: Pair<Double, Double> get() = x to y
}
