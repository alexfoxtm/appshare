import Foundation

/// Pure focal-zoom model for the shared-window mirror Zoom Spec: the Swift
/// port of `MirrorFocalZoom.kt`. Same frames, same formulas, same clamps;
/// the `MirrorFocalZoomProbe` pins them to the Kotlin behaviour.
///
/// - View points are in points, origin top-left, of size `Context.view`.
/// - Source points are frame fractions in `[0, 1]^2`. `inverse` never
///   clamps: callers decide what is inside the frame.
/// - `Context.content` is the source extent (only its shape matters).
///   `Context.baseScale` is points per source unit at gesture zoom 1. Fit
///   and fill are both just a base scale value chosen by the caller: the
///   gesture never toggles it.
///
/// Transform: `view = viewCenter + drawn * (fraction - 0.5) + offset`, where
/// `drawn = content * baseScale * gestureZoom` per axis.
enum MirrorFocalZoom {
  struct Size: Equatable {
    var width: Double
    var height: Double
  }

  struct Point: Equatable {
    var x: Double
    var y: Double
  }

  /// Gesture state: zoom against the base scale, and pan from centred.
  struct State: Equatable {
    var gestureZoom: Double
    var offset: Point
  }

  /// Everything the transform derives from. `baseScale` is the only place
  /// fit/fill appears; `minScale`/`maxScale` bound only `State.gestureZoom`.
  struct Context: Equatable {
    var view: Size
    var content: Size
    var baseScale: Double
    var maxScale: Double
    var minScale: Double = 1.0
  }

  /// Rest state: whole frame fitted, centred.
  static func initial() -> State {
    State(gestureZoom: 1, offset: Point(x: 0, y: 0))
  }

  /// `value` held to `[minScale, maxScale]`; non-finite reads as the floor.
  static func clampScale(_ value: Double, minScale: Double, maxScale: Double) -> Double {
    if !value.isFinite { return minScale }
    if value < minScale { return minScale }
    if value > maxScale { return maxScale }
    return value
  }

  /// Drawn size in view units at `gestureZoom`.
  static func drawnSize(content: Size, baseScale: Double, gestureZoom: Double) -> Size {
    Size(
      width: content.width * baseScale * gestureZoom,
      height: content.height * baseScale * gestureZoom)
  }

  /// Pan half-extents at `gestureZoom`: zero on an axis where the drawn
  /// picture is smaller than the view. Degenerate inputs centre the picture.
  static func panLimits(view: Size, content: Size, baseScale: Double, gestureZoom: Double) -> Point {
    let drawn = drawnSize(content: content, baseScale: baseScale, gestureZoom: gestureZoom)
    return Point(x: axisLimit(drawn: drawn.width, view: view.width),
                 y: axisLimit(drawn: drawn.height, view: view.height))
  }

  private static func axisLimit(drawn: Double, view: Double) -> Double {
    if !drawn.isFinite || !view.isFinite { return 0 }
    return max(0, (drawn - view) / 2)
  }

  private static func sanitizeZoom(_ gestureZoom: Double, ctx: Context) -> Double {
    if gestureZoom.isFinite && gestureZoom > 0 {
      return clampScale(gestureZoom, minScale: ctx.minScale, maxScale: ctx.maxScale)
    }
    return ctx.minScale
  }

  private static func clampOffset(_ offset: Point, limits: Point) -> Point {
    Point(x: min(max(offset.x, -limits.x), limits.x),
          y: min(max(offset.y, -limits.y), limits.y))
  }

  /// One gesture step: scale by `factor` around `focal`, then translate by
  /// `pan`. The source point under `focal` lands on `focal + pan`; a zero
  /// `pan` leaves `focal` fixed. A non-positive or non-finite `factor` keeps
  /// the zoom (the pan still applies); the result is held to the zoom and
  /// pan limits.
  ///
  /// For a pinch, call with `focal` = previous midpoint and
  /// `pan` = `newMid - previousMid`.
  static func step(
    _ state: State, focal: Point, factor: Double, pan: Point, ctx: Context
  ) -> State {
    let start = sanitizeZoom(state.gestureZoom, ctx: ctx)
    let safeFactor = factor.isFinite && factor > 0 ? factor : 1
    let next = clampScale(start * safeFactor, minScale: ctx.minScale, maxScale: ctx.maxScale)
    let ratio = next / start
    let cx = ctx.view.width / 2
    let cy = ctx.view.height / 2
    let raw = Point(
      x: focal.x + pan.x - cx - (focal.x - cx - state.offset.x) * ratio,
      y: focal.y + pan.y - cy - (focal.y - cy - state.offset.y) * ratio)
    return State(
      gestureZoom: next,
      offset: clampOffset(
        raw, limits: panLimits(
          view: ctx.view, content: ctx.content, baseScale: ctx.baseScale, gestureZoom: next)))
  }

  /// Source fraction under `viewPoint`. Nil when the drawn size is not
  /// positive or the result is not finite. Never clamped.
  static func inverse(_ viewPoint: Point, state: State, ctx: Context) -> Point? {
    let drawn = drawnSize(content: ctx.content, baseScale: ctx.baseScale, gestureZoom: state.gestureZoom)
    if !(drawn.width > 0) || !(drawn.height > 0) { return nil }
    if !drawn.width.isFinite || !drawn.height.isFinite { return nil }
    let cx = ctx.view.width / 2
    let cy = ctx.view.height / 2
    let x = 0.5 + (viewPoint.x - cx - state.offset.x) / drawn.width
    let y = 0.5 + (viewPoint.y - cy - state.offset.y) / drawn.height
    if !x.isFinite || !y.isFinite { return nil }
    return Point(x: x, y: y)
  }

  /// View point over `fraction`. Nil under the same degeneracy as `inverse`.
  static func forward(_ fraction: Point, state: State, ctx: Context) -> Point? {
    let drawn = drawnSize(content: ctx.content, baseScale: ctx.baseScale, gestureZoom: state.gestureZoom)
    if !(drawn.width > 0) || !(drawn.height > 0) { return nil }
    if !drawn.width.isFinite || !drawn.height.isFinite { return nil }
    if !fraction.x.isFinite || !fraction.y.isFinite { return nil }
    let cx = ctx.view.width / 2
    let cy = ctx.view.height / 2
    return Point(
      x: cx + drawn.width * (fraction.x - 0.5) + state.offset.x,
      y: cy + drawn.height * (fraction.y - 0.5) + state.offset.y)
  }

  /// A fit/fill (or stream-shape) change: same logical gesture zoom, offset
  /// re-derived against the new limits.
  static func withBaseScale(_ state: State, ctx: Context, newBaseScale: Double) -> State {
    let kept = state.gestureZoom.isFinite && state.gestureZoom > 0 ? state.gestureZoom : ctx.minScale
    return State(
      gestureZoom: kept,
      offset: clampOffset(
        state.offset, limits: panLimits(
          view: ctx.view, content: ctx.content, baseScale: newBaseScale, gestureZoom: kept)))
  }

  /// A fold/resize: same logical gesture zoom and pan, re-derived against
  /// the new view size (re-clamped only where the new limits are tighter).
  static func withViewSize(_ state: State, ctx: Context, newView: Size) -> State {
    let kept = state.gestureZoom.isFinite && state.gestureZoom > 0 ? state.gestureZoom : ctx.minScale
    return State(
      gestureZoom: kept,
      offset: clampOffset(
        state.offset, limits: panLimits(
          view: newView, content: ctx.content, baseScale: ctx.baseScale, gestureZoom: kept)))
  }
}
