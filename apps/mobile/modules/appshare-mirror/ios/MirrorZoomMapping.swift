import Foundation

/// The exact correspondence between the mirror's pan model and the zoom
/// scroll view's content offset (the scroll-zoom design, §3). Pure: no view.
///
/// The scroll view is the carrier of the drawing. Its content view is centred
/// in `max(contentSize, bounds)` (the center trick), so the picture's origin
/// on screen is
///
///     q = max(D, P)/2 - D/2 - o
///
/// per axis, where `D` is the drawn size, `P` the pane and `o` the offset.
/// The mirror draws at `q = (P - D)/2 + pan`, so the two readings are affine:
///
///     pan = clamp((D - P)/2 - o, limits: max(0, (D - P)/2))
///     o   = clamp((D - P)/2 - pan, 0, max(0, D - P))
///
/// and the scroll view's own offset clamp *is* `MirrorGeometry.panLimits`:
/// when `D >= P`, `pan` spans exactly `±(D - P)/2`; when `D < P`, the offset
/// is pinned to zero and so is the pan. The mapping never replaces the pan
/// model, it re-reads it.
enum MirrorZoomMapping {
  /// The offset range on one axis: the scroll view's clamp.
  static func offsetLimit(drawn: Double, pane: Double) -> Double {
    max(0, drawn - pane)
  }

  /// The pan the mirror's formulas would have stored for this offset.
  static func pan(
    contentOffset: MirrorGeometry.Point, drawn: MirrorGeometry.Size, pane: MirrorGeometry.Size
  ) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: axisPan(offset: contentOffset.x, drawn: drawn.width, pane: pane.width),
      y: axisPan(offset: contentOffset.y, drawn: drawn.height, pane: pane.height))
  }

  /// The offset that draws this pan: idempotent with the scroll view's clamp.
  static func contentOffset(
    pan: MirrorGeometry.Point, drawn: MirrorGeometry.Size, pane: MirrorGeometry.Size
  ) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: axisOffset(pan: pan.x, drawn: drawn.width, pane: pane.width),
      y: axisOffset(pan: pan.y, drawn: drawn.height, pane: pane.height))
  }

  /// The picture's origin on screen for an offset (the center trick's rule).
  static func origin(
    contentOffset: MirrorGeometry.Point, drawn: MirrorGeometry.Size, pane: MirrorGeometry.Size
  ) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: max(drawn.width, pane.width) / 2 - drawn.width / 2 - contentOffset.x,
      y: max(drawn.height, pane.height) / 2 - drawn.height / 2 - contentOffset.y)
  }

  /// A pane point as a frame fraction, through the scroll view's transform.
  /// Not clamped; nil when nothing is drawn or the result is not finite.
  static func fraction(
    point: MirrorGeometry.Point, contentOffset: MirrorGeometry.Point,
    drawn: MirrorGeometry.Size, pane: MirrorGeometry.Size
  ) -> MirrorGeometry.Point? {
    guard drawn.width > 0, drawn.height > 0 else { return nil }
    let q = origin(contentOffset: contentOffset, drawn: drawn, pane: pane)
    let x = (point.x - q.x) / drawn.width
    let y = (point.y - q.y) / drawn.height
    guard x.isFinite, y.isFinite else { return nil }
    return MirrorGeometry.Point(x: x, y: y)
  }

  /// Where the gesture scale comes to rest on iOS: the low band only.
  ///
  /// `MirrorGeometry.settleZoom` stays for the JS mirror and Android, but its
  /// second rule (snap to the cover) is retired here: Fit/Fill is a mode, not
  /// a reading of the zoom, so passing through or ending on the cover changes
  /// nothing.
  static func settleGesture(_ gestureScale: Double) -> Double {
    guard gestureScale.isFinite else { return MirrorGeometry.minZoom }
    return gestureScale < MirrorGeometry.pinchSettle ? MirrorGeometry.minZoom : gestureScale
  }

  private static func axisPan(offset: Double, drawn: Double, pane: Double) -> Double {
    // The pan's half-extent is half the offset range (MirrorGeometry.panLimits).
    let limit = offsetLimit(drawn: drawn, pane: pane) / 2
    let raw = (drawn - pane) / 2 - offset
    return min(max(raw, -limit), limit)
  }

  private static func axisOffset(pan: Double, drawn: Double, pane: Double) -> Double {
    let limit = offsetLimit(drawn: drawn, pane: pane)
    let raw = (drawn - pane) / 2 - pan
    return min(max(raw, 0), limit)
  }
}
