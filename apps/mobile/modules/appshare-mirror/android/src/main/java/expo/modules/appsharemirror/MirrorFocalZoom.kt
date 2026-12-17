package expo.modules.appsharemirror

/**
 * Pure focal-zoom model for the shared-window mirror Zoom Spec.
 *
 * The view owns classification, the picture and the wire; this object only
 * turns gestures into a zoom transform and maps taps back to the source.
 * It intentionally duplicates no [MirrorGeometry] state: the pinch stroke
 * holds its own cursor below.
 *
 * Frames:
 * - View points are in layout units (dp on Android, points on iOS),
 *   origin top-left, of size [Context.view].
 * - Source points are frame fractions in `[0, 1]^2`, the same fractions the
 *   host `InputEvent` maps onto the source itself. [inverse] never clamps:
 *   callers decide what is inside the frame.
 * - [Context.content] is the source extent in arbitrary units (stream pixels
 *   in practice; only its shape matters). [Context.baseScale] is view units
 *   per source unit at gesture zoom 1. Fit and fill are both just a base
 *   scale value chosen by the caller: the gesture never toggles it.
 *
 * Transform: `view = viewCenter + drawn * (fraction - 0.5) + offset`, where
 * `drawn = content * baseScale * gestureZoom` per axis and `offset` is the
 * pan from centred. `gestureZoom` is clamped to
 * `[minScale, maxScale]`; `offset` to the pan limits at the current zoom.
 *
 * One [step] applies a scale factor AND a pan translation together around
 * [focal]: the source point under [focal] before the step lands on
 * `focal + pan` after it, so with a zero pan the focal point stays fixed.
 * The scale uses the post-clamp effective ratio, so clamp transitions are
 * continuous: pushing past the ceiling holds, and reversing leaves at once.
 * Unclamped successive steps compose exactly to one step from the baseline
 * (each step's focal is the previous step's `focal + pan`, i.e. the fingers
 * are tracked), so a gesture sequence never drifts.
 *
 * The per-sample path cannot use [step]: it returns fresh [State] and
 * [Point] instances per call, and the pinch stroke must allocate nothing
 * per sample (see `aPinchSampleAllocatesNothing`). [Cursor] plus [stepInto]
 * is the same arithmetic with the same operation order, writing a caller-
 * owned cursor instead: bit-identical on every input, allocation-free.
 * MirrorFocalPortTest pins the two together.
 */
object MirrorFocalZoom {
  data class Size(val width: Double, val height: Double)

  data class Point(val x: Double, val y: Double)

  /** Gesture state: zoom against the base scale, and pan from centred. */
  data class State(val gestureZoom: Double, val offset: Point)

  /**
   * Everything the transform derives from. [baseScale] is the only place
   * fit/fill appears; [minScale]/[maxScale] bound only [State.gestureZoom].
   */
  data class Context(
    val view: Size,
    val content: Size,
    val baseScale: Double,
    val maxScale: Double,
    val minScale: Double = 1.0,
  )

  /**
   * Reusable gesture state for the per-sample path: the same two numbers
   * [State] carries, writable in place. The pinch stroke owns one per
   * stroke; nothing per sample is allocated through it.
   */
  class Cursor {
    var gestureZoom: Double = 1.0
    var offsetX: Double = 0.0
    var offsetY: Double = 0.0
  }

  /** Rest state: whole frame fitted, centred. */
  fun initial(): State = State(1.0, Point(0.0, 0.0))

  /** [value] held to `[minScale, maxScale]`; non-finite reads as the floor. */
  fun clampScale(value: Double, minScale: Double, maxScale: Double): Double {
    if (!value.isFinite()) return minScale
    if (value < minScale) return minScale
    if (value > maxScale) return maxScale
    return value
  }

  /** Drawn size in view units at [gestureZoom]. */
  fun drawnSize(content: Size, baseScale: Double, gestureZoom: Double): Size =
    Size(content.width * baseScale * gestureZoom, content.height * baseScale * gestureZoom)

  /**
   * Pan half-extents at [gestureZoom]: zero on an axis where the drawn
   * picture is smaller than the view. Degenerate inputs centre the picture.
   */
  fun panLimits(view: Size, content: Size, baseScale: Double, gestureZoom: Double): Point {
    val drawn = drawnSize(content, baseScale, gestureZoom)
    return Point(axisLimit(drawn.width, view.width), axisLimit(drawn.height, view.height))
  }

  private fun axisLimit(drawn: Double, view: Double): Double {
    if (!drawn.isFinite() || !view.isFinite()) return 0.0
    return maxOf(0.0, (drawn - view) / 2.0)
  }

  private fun sanitizeZoom(gestureZoom: Double, ctx: Context): Double =
    if (gestureZoom.isFinite() && gestureZoom > 0.0) {
      clampScale(gestureZoom, ctx.minScale, ctx.maxScale)
    } else {
      ctx.minScale
    }

  /**
   * One gesture step: scale by [factor] around [focal], then translate by
   * [pan]. The source point under [focal] lands on `focal + pan`; a zero
   * [pan] leaves [focal] fixed. A non-positive or non-finite [factor] keeps
   * the zoom (the pan still applies). A non-finite focal, pan or start
   * offset sanitizes the offset to the centre (never NaN, never a
   * valid-looking pan); the result is held to the zoom and pan limits.
   *
   * For a pinch, call with `focal` = previous midpoint and
   * `pan` = `newMid - previousMid`.
   */
  fun step(state: State, focal: Point, factor: Double, pan: Point, ctx: Context): State {
    val start = sanitizeZoom(state.gestureZoom, ctx)
    val safeFactor = if (factor.isFinite() && factor > 0.0) factor else 1.0
    val next = clampScale(start * safeFactor, ctx.minScale, ctx.maxScale)
    val ratio = next / start
    val cx = ctx.view.width / 2.0
    val cy = ctx.view.height / 2.0
    val rawX = focal.x + pan.x - cx - (focal.x - cx - state.offset.x) * ratio
    val rawY = focal.y + pan.y - cy - (focal.y - cy - state.offset.y) * ratio
    // A non-finite anchor (focal, pan or start offset) poisons the raw
    // offset to NaN, which coerceIn passes through untouched. Sanitize to
    // the centre instead: a poisoned anchor recentres, never NaNs the state
    // and never launders into a valid-looking pan.
    val safeX = if (rawX.isFinite()) rawX else 0.0
    val safeY = if (rawY.isFinite()) rawY else 0.0
    val limits = panLimits(ctx.view, ctx.content, ctx.baseScale, next)
    return State(
      next,
      Point(
        safeX.coerceIn(-limits.x, limits.x),
        safeY.coerceIn(-limits.y, limits.y),
      ),
    )
  }

  /**
   * [step] without the per-call allocations: the same operations in the
   * same order, writing [out] instead of returning fresh instances. The
   * pinch stroke calls this on every touch sample.
   *
   * The stroke pre-guards its spacing (positive and finite), so [factor] is
   * positive and finite on the reachable path; the sanitizers below only
   * cover direct calls, exactly as [step] covers them.
   */
  fun stepInto(
    zoom: Double,
    offsetX: Double,
    offsetY: Double,
    focalX: Double,
    focalY: Double,
    factor: Double,
    panX: Double,
    panY: Double,
    viewWidth: Double,
    viewHeight: Double,
    contentWidth: Double,
    contentHeight: Double,
    baseScale: Double,
    minScale: Double,
    maxScale: Double,
    out: Cursor,
  ) {
    val start = if (zoom.isFinite() && zoom > 0.0) {
      clampScale(zoom, minScale, maxScale)
    } else {
      minScale
    }
    val safeFactor = if (factor.isFinite() && factor > 0.0) factor else 1.0
    val next = clampScale(start * safeFactor, minScale, maxScale)
    val ratio = next / start
    val cx = viewWidth / 2.0
    val cy = viewHeight / 2.0
    val rawX = focalX + panX - cx - (focalX - cx - offsetX) * ratio
    val rawY = focalY + panY - cy - (focalY - cy - offsetY) * ratio
    // Same poison rule as [step]: a non-finite raw recentres, because
    // coerceIn passes NaN through untouched.
    val safeX = if (rawX.isFinite()) rawX else 0.0
    val safeY = if (rawY.isFinite()) rawY else 0.0
    val limitX = axisLimit(contentWidth * baseScale * next, viewWidth)
    val limitY = axisLimit(contentHeight * baseScale * next, viewHeight)
    out.gestureZoom = next
    out.offsetX = safeX.coerceIn(-limitX, limitX)
    out.offsetY = safeY.coerceIn(-limitY, limitY)
  }

  /**
   * Source fraction under [viewPoint]. Null when the drawn size is not
   * positive or the result is not finite. Never clamped.
   */
  fun inverse(viewPoint: Point, state: State, ctx: Context): Point? {
    val drawn = drawnSize(ctx.content, ctx.baseScale, state.gestureZoom)
    if (!(drawn.width > 0.0) || !(drawn.height > 0.0)) return null
    if (!drawn.width.isFinite() || !drawn.height.isFinite()) return null
    val cx = ctx.view.width / 2.0
    val cy = ctx.view.height / 2.0
    val x = 0.5 + (viewPoint.x - cx - state.offset.x) / drawn.width
    val y = 0.5 + (viewPoint.y - cy - state.offset.y) / drawn.height
    if (!x.isFinite() || !y.isFinite()) return null
    return Point(x, y)
  }

  /** View point over [fraction]. Null under the same degeneracy as [inverse]. */
  fun forward(fraction: Point, state: State, ctx: Context): Point? {
    val drawn = drawnSize(ctx.content, ctx.baseScale, state.gestureZoom)
    if (!(drawn.width > 0.0) || !(drawn.height > 0.0)) return null
    if (!drawn.width.isFinite() || !drawn.height.isFinite()) return null
    if (!fraction.x.isFinite() || !fraction.y.isFinite()) return null
    val cx = ctx.view.width / 2.0
    val cy = ctx.view.height / 2.0
    return Point(
      cx + drawn.width * (fraction.x - 0.5) + state.offset.x,
      cy + drawn.height * (fraction.y - 0.5) + state.offset.y,
    )
  }

  /**
   * A fit/fill (or stream-shape) change: same logical gesture zoom, offset
   * re-derived against the new limits. The gesture zoom is preserved
   * exactly; only a degenerate zoom sanitises to the floor.
   */
  fun withBaseScale(state: State, ctx: Context, newBaseScale: Double): State {
    val kept = if (state.gestureZoom.isFinite() && state.gestureZoom > 0.0) {
      state.gestureZoom
    } else {
      ctx.minScale
    }
    val limits = panLimits(ctx.view, ctx.content, newBaseScale, kept)
    // A stored non-finite offset recentres for the same poison reason as
    // [step]: coerceIn passes NaN through untouched.
    val safeX = if (state.offset.x.isFinite()) state.offset.x else 0.0
    val safeY = if (state.offset.y.isFinite()) state.offset.y else 0.0
    return State(
      kept,
      Point(
        safeX.coerceIn(-limits.x, limits.x),
        safeY.coerceIn(-limits.y, limits.y),
      ),
    )
  }

  /**
   * A fold/resize: same logical gesture zoom and pan, re-derived against the
   * new view size. The zoom is held to the context's range because the fold
   * re-derives it too - a smaller view lowers the ceiling, and a Fill floor
   * can rise above the kept zoom - so the result never leaves the drawing.
   * The offset is re-clamped only where the new limits are tighter.
   */
  fun withViewSize(state: State, ctx: Context, newView: Size): State {
    val raw = if (state.gestureZoom.isFinite() && state.gestureZoom > 0.0) {
      state.gestureZoom
    } else {
      ctx.minScale
    }
    val floor = if (ctx.minScale.isFinite() && ctx.minScale > 0.0) ctx.minScale else 1.0
    val ceiling = if (ctx.maxScale.isFinite() && ctx.maxScale >= floor) ctx.maxScale else floor
    val kept = clampScale(raw, floor, ceiling)
    val limits = panLimits(newView, ctx.content, ctx.baseScale, kept)
    // Same stored-offset poison rule as [withBaseScale].
    val safeX = if (state.offset.x.isFinite()) state.offset.x else 0.0
    val safeY = if (state.offset.y.isFinite()) state.offset.y else 0.0
    return State(
      kept,
      Point(
        safeX.coerceIn(-limits.x, limits.x),
        safeY.coerceIn(-limits.y, limits.y),
      ),
    )
  }
}
