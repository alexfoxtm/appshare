import Foundation

/// One two-finger pinch's arithmetic, kept pure so a sample sequence is
/// testable without a device. The view owns classification, the picture and
/// the wire; this type only turns finger samples into zoom and pan.
///
/// Every sample is a step from the previous one: the fingers' midpoint moves
/// and their spacing changes by a factor. `MirrorGeometry.pinchStep` keeps the
/// picture point under the fingers and holds the result to the zoom and pan
/// limits. While nothing is clamped the steps compose to the same state as one
/// step from the first sample, so the sequence never drifts.
///
/// The pane, picture and ceiling are fixed for the stroke: the view cancels a
/// stroke whenever any of them changes.
final class MirrorPinchStroke {
  private(set) var zoom: Double
  private(set) var pan: MirrorGeometry.Point

  private let pane: MirrorGeometry.Size
  private let fitted: MirrorGeometry.Size
  private let ceiling: Double
  private var lastSpacing: Double
  private var lastMid: MirrorGeometry.Point

  init(
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size, ceiling: Double,
    startZoom: Double, startPan: MirrorGeometry.Point,
    spacing: Double, mid: MirrorGeometry.Point
  ) {
    self.pane = pane
    self.fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    self.ceiling = ceiling
    zoom = startZoom
    pan = startPan
    lastSpacing = spacing
    lastMid = mid
  }

  /// A finger re-landed: the next step starts from where the fingers are now.
  func rebaseline(spacing: Double, mid: MirrorGeometry.Point) {
    lastSpacing = spacing
    lastMid = mid
  }

  /// One sample of both fingers; false when the spacing cannot make a step.
  @discardableResult
  func sample(spacing: Double, mid: MirrorGeometry.Point) -> Bool {
    guard lastSpacing > 0, spacing > 0, spacing.isFinite else { return false }
    let step = MirrorGeometry.pinchStep(
      zoom: zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: ceiling,
      from: lastMid, to: mid, factor: spacing / lastSpacing)
    zoom = step.zoom
    pan = step.pan
    lastSpacing = spacing
    lastMid = mid
    return true
  }
}

/// The 30 Hz cadence of intermediate viewport events to JavaScript (§4.4).
///
/// It never gates the native transform: the view applies that on every sample
/// and asks this type only when the JS event may go out. At most one trailing
/// delivery is pending, and it delivers the state at the time it runs, so the
/// newest move is never dropped. The caller owns the handler and cancels the
/// pending delivery through `cancel`.
final class MirrorEmitCadence {
  enum Decision: Equatable {
    /// Send the viewport now.
    case emitNow
    /// Send the viewport after `delayMs`; this is the one pending delivery.
    case emitLater(delayMs: Int64)
    /// A trailing delivery is already pending; it will carry the latest state.
    case keepPending
  }

  /// §4.4: intermediate pinch moves go out at most 30 times a second.
  static let intervalMs: Int64 = 34

  private let intervalMs: Int64
  // Half the minimum value: `now - lastEmit` must not overflow on the first call.
  private var lastEmit = Int64.min / 2
  private var pendingAt: Int64?

  init(intervalMs: Int64 = MirrorEmitCadence.intervalMs) {
    self.intervalMs = intervalMs
  }

  func offer(now: Int64) -> Decision {
    if now - lastEmit >= intervalMs {
      lastEmit = now
      pendingAt = nil
      return .emitNow
    }
    if pendingAt != nil { return .keepPending }
    let at = lastEmit + intervalMs
    pendingAt = at
    return .emitLater(delayMs: at - now)
  }

  /// The trailing delivery ran at `now`.
  func delivered(now: Int64) {
    lastEmit = now
    pendingAt = nil
  }

  func cancel() {
    pendingAt = nil
  }
}
