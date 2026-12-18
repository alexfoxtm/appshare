package expo.modules.appsharemirror

/**
 * Pure zoom geometry for the shared-window mirror module (§5 of the spec).
 * The Swift side implements these same formulas; the §8 vectors hold on
 * iPhone, iPad and Galaxy alike. Sizes in layout units (dp); `picture` in
 * stream pixels — only its shape matters. Zoom is a ratio against the
 * aspect fit: zoom 1 is the whole picture fitted in the pane.
 *
 * Pointer fractions name a pixel inside the picture, on both platforms and
 * on every pointer path: the far edge is the last pixel's centre,
 * `(pixels - 0.5) / pixels`, capped at `1 - EDGE_TOLERANCE`. A fraction
 * within `EDGE_TOLERANCE` of the frame edge counts as on the frame: fitting
 * a 1440-wide picture into a 393 dp pane leaves the fitted edge at
 * 392.99999999999994, so an exactly-on-edge tap can land at -7.23e-17.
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

  /** `startAt = "auto"` fills while the cover crops at most a sixth of one axis. */
  const val AUTO_FILL_COVER = 1.2

  /**
   * The `startAt = "auto"` limit on a pane taller than the picture. Filling
   * such a pane crops only the picture's sides: the Mac's menu bar and Dock
   * stay whole, so the letterbox bands a fit would leave (a near-square inner
   * screen wastes more than a third of its height on a 16:10 Mac) are worth a
   * wider crop than [AUTO_FILL_COVER] allows. Beyond this the cut reaches the
   * middle of the Mac's screen and a fit is the honest start.
   */
  const val AUTO_FILL_SIDE_COVER = 2.0

  /** Fractions this close to a frame edge are the edge, not the letterbox. */
  const val EDGE_TOLERANCE = 1e-9

  /**
   * The Duo's re-chosen Fit or Fill threshold (`MIRROR_AUTO_FILL_MAX_COVER` in the JS rule).
   * The Android view's first frame uses [autoFillCover] instead: [AUTO_FILL_COVER], or
   * [AUTO_FILL_SIDE_COVER] on a pane taller than the picture.
   */
  const val AUTO_FILL_MAX_COVER = 1.12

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

  /**
   * The mutable result of one pinch step. The per-sample path reuses one
   * instance: a sample must not allocate, however long the stroke runs.
   */
  class ZoomState {
    var zoom: Double = MIN_ZOOM
    var panX: Double = 0.0
    var panY: Double = 0.0
  }

  private fun isPositiveFinite(value: Double): Boolean = value.isFinite() && value > 0

  /** False when a side is zero or not finite: nothing is drawn (§5.1). */
  fun isDrawable(pane: Size, picture: Size): Boolean =
    isPositiveFinite(pane.width) && isPositiveFinite(pane.height) &&
      isPositiveFinite(picture.width) && isPositiveFinite(picture.height)

  /**
   * True when [a] and [b] describe the same picture shape: one is a
   * proportional resolution adaptation of the other (4K to 1080p). Every
   * number the zoom model reads is shape-only ([fitScale], [fittedSize],
   * [coverZoom], the pan limits), so a stroke frozen on [a] still describes a
   * drawing of [b]. Pixel dimensions are integral doubles, so the exact
   * cross-product is the test; a rounded near-miss is a real shape change and
   * reads false. An undrawable side is never the same shape.
   */
  fun sameShape(a: Size, b: Size): Boolean {
    if (!isPositiveFinite(a.width) || !isPositiveFinite(a.height) ||
      !isPositiveFinite(b.width) || !isPositiveFinite(b.height)
    ) {
      return false
    }
    val left = a.width * b.height
    val right = a.height * b.width
    if (!left.isFinite() || !right.isFinite()) return false
    return left == right
  }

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

  /**
   * Whether filling this pane would crop only the picture's sides: the
   * pane is taller (or the same shape) than the picture, so the cover is
   * height-bound and the Mac's menu bar and Dock stay visible.
   */
  fun cropsSidesOnly(pane: Size, picture: Size): Boolean =
    isDrawable(pane, picture) &&
      pane.width * picture.height <= picture.width * pane.height

  /**
   * The `startAt = "auto"` cover limit for this shape: the side-crop limit
   * when filling keeps the picture's whole height, the conservative one when
   * it would cut into the Mac's menu bar or Dock.
   */
  fun autoFillCover(pane: Size, picture: Size): Double =
    if (cropsSidesOnly(pane, picture)) AUTO_FILL_SIDE_COVER else AUTO_FILL_COVER

  /** Whether a screen share's first frame starts at the cover (`fit`, `cover` or `auto`). */
  fun startsFilled(startAt: String, pane: Size, picture: Size): Boolean = when (startAt) {
    "auto" -> isDrawable(pane, picture) && coverZoom(pane, picture) <= autoFillCover(pane, picture)
    "cover" -> true
    else -> false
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
    val out = ZoomState()
    pinchStepInto(zoom, pan.x, pan.y, pane, fitted, maxZoom, from.x, from.y, to.x, to.y, factor, out)
    return ZoomStep(out.zoom, Point(out.panX, out.panY))
  }

  /**
   * [pinchStep] written into [out]: the same arithmetic without the per-sample
   * allocations. The pinch stroke calls this on every touch sample.
   */
  fun pinchStepInto(
    zoom: Double,
    panX: Double,
    panY: Double,
    pane: Size,
    fitted: Size,
    maxZoom: Double,
    fromX: Double,
    fromY: Double,
    toX: Double,
    toY: Double,
    factor: Double,
    out: ZoomState,
  ) {
    val startZoom = if (zoom.isFinite() && zoom > 0) zoom else MIN_ZOOM
    val next = clampZoom(startZoom * factor, maxZoom)
    val ratio = next / startZoom
    val cx = pane.width / 2
    val cy = pane.height / 2
    val rawX = toX - cx - (fromX - cx - panX) * ratio
    val rawY = toY - cy - (fromY - cy - panY) * ratio
    val limitX = maxOf(0.0, (fitted.width * next - pane.width) / 2)
    val limitY = maxOf(0.0, (fitted.height * next - pane.height) / 2)
    out.zoom = next
    out.panX = rawX.coerceIn(-limitX, limitX)
    out.panY = rawY.coerceIn(-limitY, limitY)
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

  /**
   * Where a pinch with a frozen base comes to rest (§5.4): the gesture
   * factor settles to 1 inside the low band, so the drawing rests at the
   * base — at fit for a Fit stroke, at the cover for a Fill one.
   *
   * Only the low band is kept. The absolute cover snap of [settleZoom] is
   * retired from the gesture path: passing through or ending on the cover
   * changes no mode, and a Fill stroke already sits on the cover. This is
   * the Android spelling of iOS `MirrorZoomMapping.settleGesture` and the
   * `applyPinchEnd` factor settle. [settleZoom] itself stays for the §8
   * settle vectors and any absolute reading; the gesture path never calls
   * it with a cover again.
   */
  fun settleStroke(zoom: Double, base: Double): Double {
    val floor = if (base.isFinite() && base > 0.0) base else MIN_ZOOM
    if (!zoom.isFinite()) return floor
    return floor * settleZoom(zoom / floor, 1.0)
  }

  /**
   * A point in the pane as fractions of the frame, **not clamped**. Null
   * when the drawn size is not positive or the result is not finite.
   * Fractions travel to the host's `InputEvent`, which maps them onto the
   * source itself.
   */
  fun frameFraction(point: Point, pane: Size, picture: Size, zoom: Double, pan: Point): Point? {
    val fitted = fittedSize(pane, picture)
    val drawnWidth = fitted.width * zoom
    val drawnHeight = fitted.height * zoom
    if (drawnWidth <= 0 || drawnHeight <= 0) return null
    val left = pane.width / 2 - drawnWidth / 2 + pan.x
    val top = pane.height / 2 - drawnHeight / 2 + pan.y
    val x = (point.x - left) / drawnWidth
    val y = (point.y - top) / drawnHeight
    if (!x.isFinite() || !y.isFinite()) return null
    return Point(x, y)
  }

  /**
   * Both edges count as inside, with [EDGE_TOLERANCE] of slack so a fitted
   * edge's rounding is not mistaken for a letterbox touch.
   */
  fun isInsideFrame(fraction: Point): Boolean =
    fraction.x >= -EDGE_TOLERANCE && fraction.x <= 1.0 + EDGE_TOLERANCE &&
      fraction.y >= -EDGE_TOLERANCE && fraction.y <= 1.0 + EDGE_TOLERANCE

  /**
   * The largest fraction that still names a source pixel. The host indexes
   * pixels by the fraction, so the far edge is the last pixel's centre; the
   * cap keeps the value strictly below 1 for the host's exclusive bounds.
   */
  const val LAST_INTERIOR = 1.0 - EDGE_TOLERANCE

  /**
   * The same limit for a known source dimension: the centre of the last
   * pixel, `(pixels - 0.5) / pixels`, capped at [LAST_INTERIOR].
   */
  fun interiorLimit(pixels: Double): Double {
    if (!pixels.isFinite() || pixels <= 0.0) return LAST_INTERIOR
    return minOf(LAST_INTERIOR, maxOf(0.0, (pixels - 0.5) / pixels))
  }

  /**
   * Each axis held to the frame, the far edge kept inside the last source
   * pixel when the picture's pixel dimensions are known.
   */
  fun clampToFrame(fraction: Point, picture: Size? = null): Point {
    val limitX = picture?.let { interiorLimit(it.width) } ?: LAST_INTERIOR
    val limitY = picture?.let { interiorLimit(it.height) } ?: LAST_INTERIOR
    return Point(
      x = fraction.x.coerceIn(0.0, limitX),
      y = fraction.y.coerceIn(0.0, limitY),
    )
  }

  /**
   * A scroll event from two frame fractions: `x, y` is the clamped
   * midpoint, `dx, dy` is `to - from`, signed and not clamped.
   */
  fun frameScroll(from: Point, to: Point, picture: Size? = null): ScrollDelta {
    val mid = clampToFrame(Point((from.x + to.x) / 2, (from.y + to.y) / 2), picture)
    return ScrollDelta(mid.x, mid.y, to.x - from.x, to.y - from.y)
  }

  data class ScrollDelta(val x: Double, val y: Double, val dx: Double, val dy: Double)
}

/**
 * An open press: one finger down whose `leftUp` has not been sent yet.
 * [fraction] is the last valid in-frame point and is non-null exactly while
 * a down is unreleased. The release rule is the only place the press is
 * cleared, so a down is never left without its up — including across a
 * collapsed pane. Every stored fraction is clamped by [MirrorGeometry.clampToFrame],
 * so the far edge always names an interior pixel.
 */
class MirrorPress {
  var fraction: MirrorGeometry.Point? = null
    private set

  val isDown: Boolean get() = fraction != null

  /** Already down, null, or outside the frame: return null, change nothing. */
  fun begin(raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = null): MirrorGeometry.Point? {
    if (fraction != null || raw == null || !MirrorGeometry.isInsideFrame(raw)) return null
    val clamped = MirrorGeometry.clampToFrame(raw, picture)
    fraction = clamped
    return clamped
  }

  /** Not down or null: return null, keep the cache. Else store and return the clamp. */
  fun move(raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = null): MirrorGeometry.Point? {
    if (fraction == null || raw == null) return null
    val clamped = MirrorGeometry.clampToFrame(raw, picture)
    fraction = clamped
    return clamped
  }

  /**
   * Not down: return null. Else the clamped raw point, or the cached
   * fraction when raw is null. Clears.
   */
  fun release(raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = null): MirrorGeometry.Point? {
    if (fraction == null) return null
    val result = if (raw == null) fraction else MirrorGeometry.clampToFrame(raw, picture)
    fraction = null
    return result
  }
}
