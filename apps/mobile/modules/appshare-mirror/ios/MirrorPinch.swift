import Foundation

/// Fit/Fill as a frozen base scale: Fit draws at the whole frame (gesture zoom
/// 1), Fill at the cover. A stroke freezes one of them; the gesture magnifies
/// on top and never changes it.
enum MirrorBaseScale: Equatable {
  case fit
  case fill
}

extension MirrorBaseScale {
  /// The drawing's floor at this base: gesture zoom 1 for Fit, the cover for
  /// Fill (1 with no drawable picture). A Fill drawing never drops under the
  /// cover, so it can never report fit.
  func floor(pane: MirrorGeometry.Size, picture: MirrorGeometry.Size?) -> Double {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      return MirrorGeometry.minZoom
    }
    return self == .fill
      ? MirrorGeometry.coverZoom(pane: pane, picture: picture)
      : MirrorGeometry.minZoom
  }

  /// §5.5 for a new pane, a new picture, or both, with this base as the
  /// floor. Fit first: a view at zoom 1 stays fitted, even when the shapes
  /// matched and zoom 1 was also the cover. Cover only from above fit.
  /// Anything else keeps its value, held to the new range. The pan scales
  /// with the pane and is held to the new limits. A Fill base retargets
  /// whatever the zoom reads, even a stale fit, up to the new cover, so a
  /// Fill drawing never comes back under it.
  func resolvedGeometry(
    zoom: Double, pan: MirrorGeometry.Point,
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size,
    oldCover: Double?, oldPane: MirrorGeometry.Size
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let scaleX = oldPane.width > 0 ? pane.width / oldPane.width : 1
    let scaleY = oldPane.height > 0 ? pane.height / oldPane.height : 1
    let scaled = MirrorGeometry.Point(x: pan.x * scaleX, y: pan.y * scaleY)
    let raw: (zoom: Double, pan: MirrorGeometry.Point)
    if zoom == MirrorGeometry.minZoom {
      raw = (MirrorGeometry.minZoom, .zero)
    } else if let oldCover, zoom == oldCover {
      raw = (cover, MirrorGeometry.clampPan(
        scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: cover)))
    } else {
      let kept = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
      raw = kept == MirrorGeometry.minZoom
        ? (kept, .zero)
        : (kept, MirrorGeometry.clampPan(
          scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: kept)))
    }
    if self == .fill, raw.zoom < cover {
      return (cover, MirrorGeometry.clampPan(
        raw.pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: cover)))
    }
    return raw
  }
}

/// A command that moves the base, with the drawing it establishes. Fit and
/// Fill are the switch; a first frame is a new share's start. Pure so the
/// transitions are tested by value without a UIKit view.
enum MirrorBaseCommand: Equatable {
  case fit
  case fill
  /// A window share always starts at fit and ignores `startAt`; a screen
  /// share starts at `startAt`.
  case firstFrame(isWindowShare: Bool, startAt: String)

  /// The base and zoom this command establishes on a drawable picture. The
  /// pan is the caller's: the switch keeps its anchored pan, fit and a first
  /// frame centre. The base is selected absolutely, never toggled.
  func applied(
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size
  ) -> (base: MirrorBaseScale, zoom: Double) {
    switch self {
    case .fit:
      return (.fit, MirrorGeometry.minZoom)
    case .fill:
      return (.fill, MirrorGeometry.coverZoom(pane: pane, picture: picture))
    case let .firstFrame(isWindowShare, startAt):
      let base: MirrorBaseScale = isWindowShare || startAt == "fit" ? .fit : .fill
      return (
        base,
        base == .fit
          ? MirrorGeometry.minZoom
          : MirrorGeometry.coverZoom(pane: pane, picture: picture))
    }
  }
}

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
/// Fit and fill are only the base scale frozen for this stroke: gesture zoom 1
/// for a Fit stroke, the cover for a Fill one. The gesture multiplies the
/// gesture zoom and pans the offset, it never toggles the base, and a Fill
/// stroke floors at the cover, so it can never report fit. The pane, picture,
/// base and ceiling are fixed for the stroke: the view cancels a stroke
/// whenever any of them changes, and a mid-idle base change (fit/fill/setZoom
/// or a resize) re-derives the limits instead of touching a live stroke.
final class MirrorPinchStroke {
  private(set) var zoom: Double
  private(set) var pan: MirrorGeometry.Point
  /// The base frozen for this stroke; the gesture never toggles it.
  let base: MirrorBaseScale
  /// The frozen floor: gesture zoom 1 is the whole picture fitted for a Fit
  /// stroke, the cover for a Fill one. A Fill stroke floors at the cover, so
  /// it can never report fit; a Fit stroke floors at 1, so it can always come
  /// back. Computed from the frozen pane and picture, never re-derived.
  let floor: Double

  private let pane: MirrorGeometry.Size
  private let fitted: MirrorGeometry.Size
  private let ceiling: Double
  private var lastSpacing: Double
  private var lastMid: MirrorGeometry.Point

  init(
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size, ceiling: Double,
    startZoom: Double, startPan: MirrorGeometry.Point,
    spacing: Double, mid: MirrorGeometry.Point,
    base: MirrorBaseScale = .fit
  ) {
    self.pane = pane
    self.fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    self.ceiling = ceiling
    self.base = base
    self.floor = base == .fill
      ? MirrorGeometry.coverZoom(pane: pane, picture: picture)
      : MirrorGeometry.minZoom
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
    // The base is the floor: clamp the gesture factor before the anchor math,
    // so a Fill sample never commits the pan of a rejected zoom (§5.4). A
    // stale fit zoom on a Fill stroke clamps up to the cover on the first
    // sample instead of reporting fit.
    let start = zoom.isFinite && zoom > 0 ? zoom : MirrorGeometry.minZoom
    let accepted = max(spacing / lastSpacing, floor / start)
    let step = MirrorGeometry.pinchStep(
      zoom: zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: ceiling,
      from: lastMid, to: mid, factor: accepted)
    // The factor clamp can land one ulp under the floor; the base is exact.
    zoom = max(step.zoom, floor)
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

/// Double-tap detection for the Mirror picture: the second of two quick,
/// close single-finger taps resets the zoom to Fit (§4.4).
///
/// Pure: the view owns the touch stream, the tap wire and the Fit command;
/// this type only decides whether a completed tap lift finishes a double.
/// It is fed exactly the taps the existing classifier committed as taps — a
/// stationary single-finger down + up. Drags, holds, two-finger strokes,
/// three-finger cancels, trackpad contacts and letterbox touches never reach
/// it: the view cancels or simply does not feed those, so the pinch/scroll
/// decisions are untouched. The two taps' wire is untouched as well: both
/// already travelled as clicks; the reset is local only, through the
/// existing Fit path, with no new wire message.
///
/// The window is `timeoutMs` after the previous tap's lift and within `slop`
/// of its position. A completing second tap consumes the pair, so a triple
/// tap reads as tap, double, tap — never double, double.
final class MirrorDoubleTap {
  /// The second lift must land inside this window after the first one.
  static let timeoutMs: Int64 = 300
  /// How far the second lift may wander from the first, in points.
  /// Generous tap wobble (~3x the drag slop), tight enough to stay
  /// deliberate on both platforms.
  static let slop = 24.0

  private let timeoutMs: Int64
  private let slop: Double
  private var lastUpMs: Int64?
  private var lastPoint = MirrorGeometry.Point.zero

  init(timeoutMs: Int64 = MirrorDoubleTap.timeoutMs, slop: Double = MirrorDoubleTap.slop) {
    self.timeoutMs = timeoutMs
    self.slop = slop
  }

  /// A committed tap lifted at `point` at `nowMs` (monotonic ms): true when
  /// this lift completes a double-tap. Degenerate positions never complete,
  /// and a clock that runs backwards starts a fresh pair instead of
  /// completing a stale one.
  func tap(x: Double, y: Double, nowMs: Int64) -> Bool {
    guard x.isFinite, y.isFinite else { return false }
    if let last = lastUpMs, nowMs >= last, nowMs - last <= timeoutMs,
      hypot(x - lastPoint.x, y - lastPoint.y) <= slop
    {
      lastUpMs = nil
      return true
    }
    lastUpMs = nowMs
    lastPoint = MirrorGeometry.Point(x: x, y: y)
    return false
  }

  /// A non-tap lift, a second finger, a system cancel, a share change, a mode
  /// change or a resize: forget the first tap so nothing later pairs with it.
  func cancel() {
    lastUpMs = nil
  }
}

/// Mid-zoom rebase for a pane or picture size change (§5.5): fold, unfold,
/// rotation, Stage Manager, the keyboard, or a Mac-side window resize.
///
/// This is the iOS port of the focal model's `withViewSize` with the
/// re-derived base: the logical gesture zoom is kept exactly — never a jump
/// to 1 from a stale reading — and the pan is held to the new pan limits —
/// never a stale pan. A degenerate zoom sanitises to the floor instead. The
/// floor is the base mode: gesture zoom 1 for Fit, the new cover for Fill,
/// so a Fill drawing never drops under its new cover.
///
/// The view resolves the §5.5 ordering (fit-first, cover retarget, Fill
/// floor) to a candidate zoom first and finishes through here; an active
/// stroke is cancelled before it, so the stroke's frozen base can never go
/// stale mid-gesture.
enum MirrorZoomRebase {
  static func rebase(
    zoom: Double, pan: MirrorGeometry.Point,
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size,
    floor: Double, ceiling: Double
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let safeFloor = floor.isFinite && floor > 0 ? floor : MirrorGeometry.minZoom
    let safeCeiling = ceiling.isFinite && ceiling >= safeFloor ? ceiling : safeFloor
    let kept: Double
    if zoom.isFinite && zoom > 0 {
      kept = min(max(zoom, safeFloor), safeCeiling)
    } else {
      kept = safeFloor
    }
    let safePan = MirrorGeometry.Point(
      x: pan.x.isFinite ? pan.x : 0,
      y: pan.y.isFinite ? pan.y : 0)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    return (
      kept,
      MirrorGeometry.clampPan(
        safePan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: kept)))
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
