import Foundation

/// The marks the touch feedback layer draws over the Mirror picture, decided
/// without a view: one ripple for a click, a distinct double ripple for a
/// secondary click, and a ring under the finger while a hold or drag is
/// active. The Android mirror draws the same marks from the same rules
/// (MirrorTouchFeedback.kt), so the two platforms stay in step.
///
/// The layer only paints what `ripples` and `holds` return and adds no
/// animation once `isActive` is false, so nothing redraws while idle. Time is
/// a parameter, so every lifetime is unit tested with a plain clock.
///
/// With the system's Reduce Motion on, the same events leave a brief static
/// mark: a shorter ripple, one ripple instead of two, and no ring fade.
final class MirrorTouchFeedback {
  enum ClickKind {
    case primary
    case secondary
  }

  struct Ripple: Equatable {
    let at: MirrorGeometry.Point
    let kind: ClickKind
    let start: Int64
    let end: Int64
  }

  final class Hold {
    let start: Int64
    private(set) var at: MirrorGeometry.Point
    private(set) var dragAt: Int64?
    private(set) var endAt: Int64?

    init(at: MirrorGeometry.Point, start: Int64) {
      self.at = at
      self.start = start
    }

    func move(to: MirrorGeometry.Point) {
      at = to
    }

    func drag(now: Int64) {
      if dragAt == nil { dragAt = now }
    }

    func end(now: Int64) {
      if endAt == nil { endAt = now }
    }
  }

  /// Read at each event by the layer, so a change in the system setting is
  /// honored without rebuilding anything.
  var animationsEnabled: Bool

  init(animationsEnabled: Bool = true) {
    self.animationsEnabled = animationsEnabled
  }

  /// 480 ms animated; a brief static mark when the system removes animations.
  var rippleLength: Int64 { animationsEnabled ? 480 : 300 }

  /// The second ring of a secondary click trails the first.
  let secondaryDelay: Int64 = 90

  /// The ring fades after release; with no animations it goes at once.
  var holdFade: Int64 { animationsEnabled ? 200 : 0 }

  private(set) var ripples: [Ripple] = []
  private(set) var holds: [Hold] = []

  var isActive: Bool { !ripples.isEmpty || !holds.isEmpty }

  /// A click was sent at `at`: one ripple from `now`.
  func tap(at: MirrorGeometry.Point, now: Int64) {
    ripples.append(Ripple(at: at, kind: .primary, start: now, end: now + rippleLength))
  }

  /// A secondary click was sent at `at`: a distinct ripple, doubled when
  /// animated.
  func secondaryTap(at: MirrorGeometry.Point, now: Int64) {
    ripples.append(Ripple(at: at, kind: .secondary, start: now, end: now + rippleLength))
    if animationsEnabled {
      let second = now + secondaryDelay
      ripples.append(Ripple(at: at, kind: .secondary, start: second, end: second + rippleLength))
    }
  }

  /// The press became a real down at `at`: the ring replaces any older one.
  func beginHold(at: MirrorGeometry.Point, now: Int64) {
    endHold(now: now)
    holds.append(Hold(at: at, start: now))
  }

  /// The press turned into a drag: the ring tightens into a dot that follows
  /// the finger.
  func beginDrag(now: Int64) {
    currentHold?.drag(now: now)
  }

  func moveHold(at: MirrorGeometry.Point) {
    currentHold?.move(to: at)
  }

  func endHold(now: Int64) {
    currentHold?.end(now: now)
  }

  /// Stop, detach, lost control or a source change: nothing of the old
  /// picture survives.
  func clear() {
    ripples.removeAll()
    holds.removeAll()
  }

  /// Expires finished marks; call before reading them for a new event.
  func tick(now: Int64) {
    ripples.removeAll { now >= $0.end }
    holds.removeAll { hold in
      guard let endAt = hold.endAt else { return false }
      return now >= endAt + holdFade
    }
  }

  private var currentHold: Hold? { holds.last { $0.endAt == nil } }
}
