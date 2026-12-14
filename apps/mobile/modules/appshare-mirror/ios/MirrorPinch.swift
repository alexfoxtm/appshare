import Foundation

/// The two-finger classification of one stroke (§4.4): the fingers are a
/// pinch when their spacing changes, and the Mac's scroll when their midpoint
/// moves. On iOS the `.pinch` outcome means "local zoom, no Mac input": the
/// zoom scroll view executes the pinch, this type only arbitrates it against
/// the Mac's scroll.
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

/// The 30 Hz cadence of intermediate viewport events to JavaScript (§4.4).
///
/// It gates only the JS event: the zoom scroll view applies its transform by
/// itself, and the view asks this type only when the viewport may go out. At
/// most one trailing delivery is pending, and it delivers the state at the
/// time it runs, so the newest move is never dropped. The caller owns the
/// handler and cancels the pending delivery through `cancel`.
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
