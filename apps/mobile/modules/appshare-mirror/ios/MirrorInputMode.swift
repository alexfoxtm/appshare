import Foundation

/// The named ways touches become Mac input. Both modes speak the existing
/// kind 8 absolute-pointer protocol: Direct Touch maps the finger itself,
/// Touchpad moves a cursor with relative finger travel. This file is pure
/// (no view, no session) so the gating and the pointer math are testable.
///
/// Touchpad is offered only while this connection holds an armed control
/// grant for a full-display picture. A single window v2 admits no continuous
/// movement, and a view-only share holds no grant at all, so both keep Direct
/// Touch. Selecting a mode never grants control.
enum MirrorInputMode: String, Equatable {
  case directTouch
  case touchpad

  /// Unknown or malformed names fall back to the default, never a new mode.
  init(wire: String?) {
    self = MirrorInputMode(rawValue: wire ?? "") == .touchpad ? .touchpad : .directTouch
  }
}

enum MirrorInputModeAvailability {
  /// Modes this native implementation can interpret.
  static let supported: [MirrorInputMode] = [.directTouch, .touchpad]

  static func available(armed: Bool, singleWindow: Bool) -> [MirrorInputMode] {
    armed && !singleWindow ? supported : [.directTouch]
  }

  static func effective(
    requested: MirrorInputMode, armed: Bool, singleWindow: Bool
  ) -> MirrorInputMode {
    requested == .touchpad && available(armed: armed, singleWindow: singleWindow).contains(.touchpad)
      ? .touchpad : .directTouch
  }

  /// The effective-mode snapshot the module returns to JavaScript.
  static func snapshot(
    requested: MirrorInputMode, armed: Bool, singleWindow: Bool
  ) -> [String: Any] {
    [
      "mode": effective(requested: requested, armed: armed, singleWindow: singleWindow).rawValue,
      "requested": requested.rawValue,
      "available": available(armed: armed, singleWindow: singleWindow).map(\.rawValue),
    ]
  }
}

/// One thing the Touchpad interpreter asks the existing pointer writer to send.
enum MirrorTrackpadEvent: Equatable {
  case pointer(action: String, fraction: MirrorGeometry.Point)
  case scroll(x: Double, y: Double, dx: Double, dy: Double)
}

/// The relative cursor over one mirror picture, in frame fractions.
///
/// Reference for the travel and clamping: Sill's Trackpad, Apache-2.0 (Sill
/// for Android, Copyright 2026 Rahim Nathwani; the wire protocol is Sill's,
/// Copyright 2026 Noah Saffer). This is an independent Swift implementation
/// for this module, not a copy: a full-frame finger travel moves the cursor
/// `travel` frames, a faster stroke gains at most `maxAcceleration`, and the
/// cursor is clamped to the last interior pixel of the picture.
///
/// The interpreter owns only the cursor and the gesture bookkeeping. It
/// returns the pointer/scroll events; the view sends them under the lease it
/// captured. Every `leftDown` it emits is balanced by exactly one `leftUp`
/// from `end`, `cancel` or `secondDown`.
struct MirrorTrackpadInterpreter {
  /// Cursor frames per finger frame at rest.
  static let travel = 1.25
  /// Modest velocity boost ceiling: never more than this times the travel.
  static let maxAcceleration = 1.5
  /// Finger speed (frames per second) that reaches the full modest boost.
  static let accelerationSpeed = 2.0
  /// Finger travel (frames) below which a stroke is still a tap.
  static let tapSlop = 0.01
  /// Two fingers must lift within this window to be a secondary click.
  static let tapWindow: Double = 0.35
  /// Floor for a delta time, so a coalesced timestamp cannot spike the boost.
  static let minInterval: Double = 1.0 / 240.0
  private static let edge = 1e-9

  private(set) var cursor: MirrorGeometry.Point?

  private var lastPoint: MirrorGeometry.Point?
  private var lastTime: Double = 0
  private var moved = false
  private var pressed = false
  private var lastSent: MirrorGeometry.Point?

  private var twoActive = false
  private var twoLast: MirrorGeometry.Point?
  private var twoMoved = false
  private var twoStart: Double = 0
  private var twoLifted = false

  /// Forget the cursor: a new picture, mode or authority owns new coordinates.
  mutating func reset() -> [MirrorTrackpadEvent] {
    let events = cancel()
    cursor = nil
    return events
  }

  /// One finger landed. Seeds the cursor once, from the first valid point.
  mutating func begin(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double
  ) -> [MirrorTrackpadEvent] {
    let events = balance()
    seed(raw, picture: picture)
    lastPoint = raw
    lastTime = time
    moved = false
    pressed = false
    twoActive = false
    twoMoved = false
    twoLifted = false
    twoLast = nil
    return events
  }

  /// The one finger moved: travel the cursor, or drag it while pressed.
  mutating func move(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double
  ) -> [MirrorTrackpadEvent] {
    guard !twoActive, let raw else { return [] }
    let previous = lastPoint ?? raw
    lastPoint = raw
    let delta = MirrorGeometry.Point(x: raw.x - previous.x, y: raw.y - previous.y)
    let dt = Swift.max(time - lastTime, Self.minInterval)
    lastTime = time
    if hypot(delta.x, delta.y) > Self.tapSlop { moved = true }
    let from = cursor ?? clamp(raw, picture: picture)
    cursor = from
    let speed = hypot(delta.x, delta.y) / dt
    let scale = Self.travel * boost(speed: speed)
    let next = clamp(
      MirrorGeometry.Point(x: from.x + delta.x * scale, y: from.y + delta.y * scale),
      picture: picture)
    cursor = next
    guard next != from else { return [] }
    if pressed { lastSent = next }
    return [.pointer(action: "move", fraction: next)]
  }

  /// The hold timer fired: a stationary finger becomes a drag press.
  mutating func hold(picture: MirrorGeometry.Size?) -> [MirrorTrackpadEvent] {
    guard !twoActive, !pressed, !moved, lastPoint != nil, let at = cursor else { return [] }
    pressed = true
    lastSent = at
    return [.pointer(action: "leftDown", fraction: at)]
  }

  /// The last finger lifted: finish a drag or send a tap, then keep the cursor.
  mutating func end(
    raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double
  ) -> [MirrorTrackpadEvent] {
    if twoActive { return endTwoFinger(time: time) }
    var events: [MirrorTrackpadEvent] = []
    if let raw { seed(raw, picture: picture) }
    if pressed {
      if let at = cursor {
        events.append(.pointer(action: "leftUp", fraction: at))
        lastSent = nil
      }
      pressed = false
    } else if !moved, let at = cursor {
      events.append(.pointer(action: "leftDown", fraction: at))
      events.append(.pointer(action: "leftUp", fraction: at))
    }
    lastPoint = nil
    moved = false
    return events
  }

  /// A second finger landed: balance a drag, drop a pending tap, start scroll.
  mutating func secondDown(
    mid: MirrorGeometry.Point?, picture: MirrorGeometry.Size?, time: Double
  ) -> [MirrorTrackpadEvent] {
    let events = balance()
    lastPoint = nil
    moved = false
    twoActive = true
    twoLast = mid
    twoMoved = false
    twoStart = time
    twoLifted = false
    if let mid { seed(mid, picture: picture) }
    return events
  }

  /// Two fingers moved: the midpoint travels, the cursor stays.
  mutating func secondMove(mid: MirrorGeometry.Point?) -> [MirrorTrackpadEvent] {
    guard twoActive, !twoLifted, let mid else { return [] }
    let previous = twoLast ?? mid
    twoLast = mid
    let dx = mid.x - previous.x
    let dy = mid.y - previous.y
    if hypot(dx, dy) > Self.tapSlop { twoMoved = true }
    guard twoMoved, let at = cursor else { return [] }
    return [.scroll(x: at.x, y: at.y, dx: dx, dy: dy)]
  }

  /// One of two fingers lifted: no reclassification, wait for the last.
  mutating func partialLift() {
    if twoActive { twoLifted = true }
  }

  /// Drop the stroke; a pressed button is balanced exactly once. Cursor kept.
  mutating func cancel() -> [MirrorTrackpadEvent] {
    let events = balance()
    lastPoint = nil
    moved = false
    twoActive = false
    twoLast = nil
    twoMoved = false
    twoLifted = false
    return events
  }

  private mutating func endTwoFinger(time: Double) -> [MirrorTrackpadEvent] {
    var events: [MirrorTrackpadEvent] = []
    if !twoMoved, let at = cursor, time - twoStart <= Self.tapWindow {
      events.append(.pointer(action: "rightDown", fraction: at))
      events.append(.pointer(action: "rightUp", fraction: at))
    }
    twoActive = false
    twoLast = nil
    twoMoved = false
    twoLifted = false
    lastPoint = nil
    return events
  }

  private mutating func balance() -> [MirrorTrackpadEvent] {
    guard pressed else { return [] }
    pressed = false
    guard let at = lastSent ?? cursor else { return [] }
    lastSent = nil
    return [.pointer(action: "leftUp", fraction: at)]
  }

  private mutating func seed(_ raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size?) {
    guard cursor == nil, let raw else { return }
    cursor = clamp(raw, picture: picture)
  }

  private func boost(speed: Double) -> Double {
    guard speed.isFinite else { return 1 }
    return 1 + (Self.maxAcceleration - 1) * Swift.min(1, speed / Self.accelerationSpeed)
  }

  private func clamp(
    _ point: MirrorGeometry.Point, picture: MirrorGeometry.Size?
  ) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: Swift.min(Swift.max(point.x, 0), limit(picture?.width)),
      y: Swift.min(Swift.max(point.y, 0), limit(picture?.height)))
  }

  /// The last interior pixel's fraction; the host indexes pixels by fraction.
  private func limit(_ pixels: Double?) -> Double {
    guard let pixels, pixels.isFinite, pixels > 0 else { return 1 - Self.edge }
    return Swift.min(1 - Self.edge, (pixels - 0.5) / pixels)
  }
}
