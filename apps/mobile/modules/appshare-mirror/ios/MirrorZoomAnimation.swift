import Foundation

/// One animated zoom command (§5.4): the frames between the drawing a command
/// found and the target it resolved.
///
/// Pure and clockless: the view owns the display link and feeds elapsed
/// milliseconds; this type answers the zoom and pan for each frame. Every
/// frame is one `MirrorGeometry.pinchStep` from the *start* state with the
/// midpoint unchanged (`from == to`), so the picture point under the anchor
/// stays under it for the whole run, and the final frame is the target the
/// command resolved - exactly the state a single step to it would give.
struct MirrorZoomAnimation {
  struct Frame: Equatable {
    var zoom: Double
    var pan: MirrorGeometry.Point
  }

  /// Short enough to feel like the command, long enough for a visible move:
  /// twelve 60 Hz frames, well under 300 ms.
  static let durationMs: Int64 = 200

  let start: Frame
  let target: Frame
  private let anchor: MirrorGeometry.Point
  private let pane: MirrorGeometry.Size
  private let fitted: MirrorGeometry.Size
  private let ceiling: Double
  private let durationMs: Int64

  init(
    start: Frame, target: Frame, anchor: MirrorGeometry.Point,
    pane: MirrorGeometry.Size, fitted: MirrorGeometry.Size, ceiling: Double,
    durationMs: Int64 = MirrorZoomAnimation.durationMs
  ) {
    self.start = start
    self.target = target
    self.anchor = anchor
    self.pane = pane
    self.fitted = fitted
    self.ceiling = ceiling
    self.durationMs = durationMs
  }

  /// The drawing at `elapsedMs` after the first frame. Ease-out cubic: the
  /// command moves off at once and settles gently on the target.
  func frame(at elapsedMs: Int64) -> Frame {
    guard elapsedMs < durationMs else { return target }
    let progress = Double(max(0, elapsedMs)) / Double(durationMs)
    let eased = 1 - pow(1 - progress, 3)
    let zoom = start.zoom + (target.zoom - start.zoom) * eased
    guard start.zoom.isFinite, start.zoom > 0, zoom.isFinite else { return target }
    let step = MirrorGeometry.pinchStep(
      zoom: start.zoom, pan: start.pan, pane: pane, fitted: fitted, maxZoom: ceiling,
      from: anchor, to: anchor, factor: zoom / start.zoom)
    return Frame(zoom: step.zoom, pan: step.pan)
  }

  func isFinished(at elapsedMs: Int64) -> Bool {
    elapsedMs >= durationMs
  }

  /// Whether a command moves in frames. A change of base applies whole: the
  /// mode change re-lays out the picture slot in the same breath, and a resize
  /// or touch between two frames would strand the drawing between the bases -
  /// a Fit from Fill stuck at 1.4x. A same-base zoom, such as Fit while
  /// already Fit, still animates.
  static func animates(animated: Bool, baseChanged: Bool) -> Bool {
    animated && !baseChanged
  }

  /// The run for one command, or nil when the target is applied once: an
  /// explicit false, Reduce Motion, or a target the drawing already has.
  /// The view applies the target in one step in those cases, exactly as the
  /// last frame would have.
  static func plan(
    animated: Bool, reduceMotion: Bool, start: Frame, target: Frame,
    anchor: MirrorGeometry.Point, pane: MirrorGeometry.Size, fitted: MirrorGeometry.Size,
    ceiling: Double
  ) -> MirrorZoomAnimation? {
    guard animated, !reduceMotion, start != target else { return nil }
    return MirrorZoomAnimation(
      start: start, target: target, anchor: anchor, pane: pane, fitted: fitted, ceiling: ceiling)
  }
}
