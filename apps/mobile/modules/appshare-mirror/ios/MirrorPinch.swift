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

/// The two-finger classification of one stroke (§4.4): the fingers are a
/// pinch when their spacing changes, and the Mac's scroll when their midpoint
/// moves.
///
/// The first sample past the slop is the noisiest one there is - both deltas
/// are barely over the threshold - so a sample where neither signal clearly
/// dominates leaves the stroke undecided instead of locking the wrong way for
/// the rest of it (the stroke is decided once, and a wrongly classified pinch
/// can never zoom again). An ambiguous stroke still decides after
/// `ambiguityTravel` slops of travel, on the larger signal, so it can never
/// stay dead. Once decided, `mode` never changes.
final class MirrorTwoFingerGesture {
  enum Mode: Equatable {
    case undecided
    case pinch
    case scroll
  }

  /// How far one signal must lead the other before one sample decides.
  static let dominance = 1.25
  /// Slops of travel after which an ambiguous stroke must decide anyway.
  static let ambiguityTravel = 3.0

  private let slop: Double
  private let pinchEnabled: Bool
  private var baselineSpacing = 0.0
  private var baselineMid = MirrorGeometry.Point.zero

  private(set) var mode = Mode.undecided

  init(slop: Double, pinchEnabled: Bool) {
    self.slop = slop
    self.pinchEnabled = pinchEnabled
  }

  /// Fingers landed or re-landed: the next decision is measured from here.
  func rebaseline(spacing: Double, mid: MirrorGeometry.Point) {
    baselineSpacing = spacing
    baselineMid = mid
  }

  /// One move sample; the mode is final once it leaves `.undecided`.
  func sample(spacing: Double, mid: MirrorGeometry.Point) -> Mode {
    if mode != .undecided { return mode }
    let moved = hypot(mid.x - baselineMid.x, mid.y - baselineMid.y)
    let spread = abs(spacing - baselineSpacing)
    // Wait for deliberate movement: a zero-motion first move must not lock
    // the stroke into scroll and let a later pinch send input.
    if moved <= slop && spread <= slop { return mode }
    if !pinchEnabled {
      mode = .scroll
      return mode
    }
    if spread > moved * Self.dominance {
      mode = .pinch
    } else if moved > spread * Self.dominance {
      mode = .scroll
    } else if max(moved, spread) < slop * Self.ambiguityTravel {
      // Ambiguous: give the gesture a few more samples to declare itself.
      mode = .undecided
    } else if spread > moved {
      mode = .pinch
    } else {
      // Ties stay the Mac's scroll, as before.
      mode = .scroll
    }
    return mode
  }
}

/// The one keyframe ask after a pinch settles sharper than fit.
///
/// A settle above fit offers one ask a few hundred milliseconds later, so a
/// continuing pinch-lift-pinch sequence asks once instead of per lift. The
/// ask is dropped by `cancel` on a new stroke, a three-finger cancel, a hidden
/// view or a lost route, and it never repeats inside `minIntervalMs` - the
/// same one-a-second floor the decoder's recovery asks keep.
///
/// It carries no timers and no wire: the view owns the dispatch, and the
/// existing kind-44 write is what a true `take` authorizes.
final class MirrorLiftAsk {
  /// Let a continuing pinch-lift-pinch finish before asking.
  static let settleDelayMs: Int64 = 400
  /// The kind-44 path keeps at most one ask a second.
  static let minIntervalMs: Int64 = 1_000

  private let settleDelayMs: Int64
  private let minIntervalMs: Int64
  private var pendingAt: Int64?
  private var lastAskAt: Int64?

  init(
    settleDelayMs: Int64 = MirrorLiftAsk.settleDelayMs,
    minIntervalMs: Int64 = MirrorLiftAsk.minIntervalMs
  ) {
    self.settleDelayMs = settleDelayMs
    self.minIntervalMs = minIntervalMs
  }

  /// A pinch settled at `settledZoom`: the delay to the one ask, or nil for
  /// no ask. At fit there is nothing to sharpen, and that settle also drops an
  /// ask still pending from an earlier one. While an ask is pending a second
  /// settle keeps the first: one ask covers both.
  func settled(_ settledZoom: Double, now: Int64) -> Int64? {
    guard settledZoom > MirrorGeometry.minZoom else {
      pendingAt = nil
      return nil
    }
    if pendingAt != nil { return nil }
    let floor = lastAskAt.map { $0 + minIntervalMs } ?? Int64.min
    let at = max(now + settleDelayMs, floor)
    pendingAt = at
    return at - now
  }

  /// The scheduled ask ran at `now`: true when it may go out. The pending ask
  /// is consumed either way - a throttled or early one is dropped, never
  /// re-armed, because the next settle offers a fresh one.
  func take(now: Int64) -> Bool {
    guard let at = pendingAt else { return false }
    pendingAt = nil
    if now < at { return false }
    if let last = lastAskAt, now - last < minIntervalMs { return false }
    lastAskAt = now
    return true
  }

  /// The settle's ask is stale: a new stroke, a cancel, a hidden view or a lost route.
  func cancel() {
    pendingAt = nil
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
