package expo.modules.appsharemirror

/**
 * Pure zoom geometry for the shared-window mirror module (§5 of the spec).
 * The Swift side implements these same formulas; the §8 vectors hold on
 * iPhone, iPad and Galaxy alike. Sizes in layout units (dp); `picture` in
 * stream pixels — only its shape matters. Zoom is a ratio against the
 * aspect fit: zoom 1 is the whole picture fitted in the pane.
 */
object MirrorGeometry {
  /** Zoom 1 is the aspect fit and the floor. A pinch never goes below it. */
  const val MIN_ZOOM = 1.0

  /** The ceiling is this many times the cover, on every device (§5.2, D1). */
  const val MAGNIFY = 5.0

  /**
   * Pinch settle band (§5.4). Ends a pinch only; `fitAvailable` never uses
   * it, and starts, commands and resizes never settle.
   */
  const val PINCH_SETTLE = 1.02

  data class Size(val width: Double, val height: Double) {
    companion object {
      val ZERO = Size(0.0, 0.0)
    }
  }

  data class Point(val x: Double, val y: Double) {
    companion object {
      val ZERO = Point(0.0, 0.0)
    }
  }

  data class ZoomStep(val zoom: Double, val pan: Point)

  private fun isPositiveFinite(value: Double): Boolean = value.isFinite() && value > 0

  /** False when a side is zero or not finite: nothing is drawn (§5.1). */
  fun isDrawable(pane: Size, picture: Size): Boolean =
    isPositiveFinite(pane.width) && isPositiveFinite(pane.height) &&
      isPositiveFinite(picture.width) && isPositiveFinite(picture.height)

  /** `fit` in §5.1: dp per picture pixel at zoom 1. Zero when undrawable. */
  fun fitScale(pane: Size, picture: Size): Double {
    if (!isDrawable(pane, picture)) return 0.0
    return minOf(pane.width / picture.width, pane.height / picture.height)
  }

  /** The picture's drawn size at zoom 1, centred in the pane (§5.1). */
  fun fittedSize(pane: Size, picture: Size): Size {
    val fit = fitScale(pane, picture)
    if (fit <= 0) return Size.ZERO
    return Size(picture.width * fit, picture.height * fit)
  }

  /**
   * The zoom at which the picture first covers the pane (§5.1). Always
   * >= 1; 1 when undrawable or when the shapes already match.
   */
  fun coverZoom(pane: Size, picture: Size): Double {
    if (!isDrawable(pane, picture)) return 1.0
    val a = pane.width / picture.width
    val d = pane.height / picture.height
    val lo = minOf(a, d)
    if (!isPositiveFinite(lo)) return 1.0
    return maxOf(a, d) / lo
  }

  /** Five times the cover (§5.2). Callers read `maxZoom`, never compute it. */
  fun maxZoom(coverZoom: Double): Double = coverZoom * MAGNIFY

  /**
   * Pan half-extents at [zoom] (§5.3). Zero on an axis where the drawn
   * picture is smaller than the pane.
   */
  fun panLimits(pane: Size, fitted: Size, zoom: Double): Point = Point(
    x = maxOf(0.0, (fitted.width * zoom - pane.width) / 2),
    y = maxOf(0.0, (fitted.height * zoom - pane.height) / 2),
  )

  fun clampPan(pan: Point, limits: Point): Point = Point(
    x = pan.x.coerceIn(-limits.x, limits.x),
    y = pan.y.coerceIn(-limits.y, limits.y),
  )

  fun clampZoom(zoom: Double, maxZoom: Double): Double {
    if (!zoom.isFinite()) return MIN_ZOOM
    return zoom.coerceIn(MIN_ZOOM, maxZoom)
  }

  /**
   * One pinch step (§5.4): [from] → [to] with the spacing changing by
   * [factor]. The point under the fingers stays under them; the result is
   * held to `1...maxZoom` and to the pan limits.
   */
  fun pinchStep(
    zoom: Double,
    pan: Point,
    pane: Size,
    fitted: Size,
    maxZoom: Double,
    from: Point,
    to: Point,
    factor: Double,
  ): ZoomStep {
    val startZoom = if (zoom.isFinite() && zoom > 0) zoom else MIN_ZOOM
    val next = clampZoom(startZoom * factor, maxZoom)
    val ratio = next / startZoom
    val cx = pane.width / 2
    val cy = pane.height / 2
    val raw = Point(
      x = to.x - cx - (from.x - cx - pan.x) * ratio,
      y = to.y - cy - (from.y - cy - pan.y) * ratio,
    )
    return ZoomStep(next, clampPan(raw, panLimits(pane, fitted, next)))
  }

  /**
   * Where a pinch comes to rest when the last finger lifts (§5.4). The
   * first rule wins when both apply.
   */
  fun settleZoom(zoom: Double, coverZoom: Double): Double {
    if (zoom < PINCH_SETTLE) return MIN_ZOOM
    if (zoom >= coverZoom && zoom < coverZoom * PINCH_SETTLE) return coverZoom
    return zoom
  }
}
