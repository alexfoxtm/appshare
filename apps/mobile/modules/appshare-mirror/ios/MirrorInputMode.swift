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
/// `tap` marks the release half of a stationary tap, so the view never has to
/// guess it from the shape of a batch.
enum MirrorTrackpadEvent: Equatable {
  case pointer(action: String, fraction: MirrorGeometry.Point, tap: Bool = false)
  case scroll(x: Double, y: Double, dx: Double, dy: Double)
}

/// Only hover crosses a frame boundary. A click or wheel sample supersedes it.
struct MirrorHardwarePointer<Lease: Equatable> {
  private var pending: (Lease, MirrorGeometry.Point)?
  var hasHover: Bool { pending != nil }

  mutating func cancel() { pending = nil }

  mutating func sample(
    lease: Lease?, direct: Bool, raw: MirrorGeometry.Point?,
    picture: MirrorGeometry.Size, secondary: Bool = false, wheelEnd: MirrorGeometry.Point? = nil
  ) -> [MirrorTrackpadEvent] {
    cancel()
    guard let lease, let raw, MirrorGeometry.isInsideFrame(raw) else { return [] }
    let at = MirrorGeometry.clampToFrame(raw, picture: picture)
    if secondary {
      return [.pointer(action: "rightDown", fraction: at), .pointer(action: "rightUp", fraction: at)]
    }
    if let wheelEnd {
      let dx = wheelEnd.x - raw.x, dy = wheelEnd.y - raw.y
      guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return [] }
      return [.scroll(x: at.x, y: at.y, dx: dx, dy: dy)]
    }
    if direct { pending = (lease, at) }
    return []
  }

  mutating func take(lease: Lease?) -> MirrorGeometry.Point? {
    defer { cancel() }
    guard let pending, pending.0 == lease else { return nil }
    return pending.1
  }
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

  private(set) var cursor: MirrorGeometry.Point?

  mutating func mouseReleased(at point: MirrorGeometry.Point) {
    cursor = point
  }

  private var lastPoint: MirrorGeometry.Point?
  /// Where this stroke first touched: slop is measured from here, never per sample.
  private var startPoint: MirrorGeometry.Point?
  private var lastTime: Double = 0
  private var moved = false
  private var pressed = false
  private var lastSent: MirrorGeometry.Point?

  private var twoActive = false
  private var twoLast: MirrorGeometry.Point?
  private var twoMoved = false
  private var twoStart: Double = 0
  private var twoLifted = false
  /// Each finger's own first contact, so opposite drifts still count as movement.
  private var twoFirstStart: MirrorGeometry.Point?
  private var twoSecondStart: MirrorGeometry.Point?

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
    let seeded = cursor == nil
    seed(raw, picture: picture)
    lastPoint = raw
    startPoint = raw
    lastTime = time
    moved = false
    pressed = false
    twoActive = false
    twoMoved = false
    twoLifted = false
    twoLast = nil
    twoFirstStart = nil
    twoSecondStart = nil
    // The Mac's pointer never saw the seeded spot: tell it where the cursor
    // now is before any click, or a tap's down/up would land somewhere else.
    if seeded, let at = cursor {
      return events + [.pointer(action: "move", fraction: at)]
    }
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
    // A run of small samples must not stay a tap: compare the whole travel.
    if crossed(startPoint, raw) { moved = true }
    if startPoint == nil { startPoint = raw }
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
    // The lift is a sample too: a stroke that only moved there is not a tap.
    if let raw {
      seed(raw, picture: picture)
      if crossed(startPoint, raw) { moved = true }
    }
    if pressed {
      if let at = cursor {
        events.append(.pointer(action: "leftUp", fraction: at))
        lastSent = nil
      }
      pressed = false
    } else if !moved, let at = cursor {
      events.append(.pointer(action: "leftDown", fraction: at))
      events.append(.pointer(action: "leftUp", fraction: at, tap: true))
    }
    lastPoint = nil
    startPoint = nil
    moved = false
    return events
  }

  /// A second finger landed: balance a drag, drop a pending tap, start scroll.
  /// Both fingers are passed so each one's own travel from its own start can
  /// disqualify the tap; the midpoint still drives the scroll.
  mutating func secondDown(
    first: MirrorGeometry.Point?, second: MirrorGeometry.Point?,
    picture: MirrorGeometry.Size?, time: Double
  ) -> [MirrorTrackpadEvent] {
    // A drag or slop already confirmed by the first finger stays confirmed:
    // a second finger must not turn it into a secondary click.
    let confirmed = moved || pressed
    let firstStart = startPoint ?? first
    let events = balance()
    let mid = midpoint(first, second)
    lastPoint = nil
    moved = false
    twoActive = true
    twoLast = mid
    twoMoved = confirmed
    twoStart = time
    twoLifted = false
    twoFirstStart = firstStart
    twoSecondStart = second
    if let mid { seed(mid, picture: picture) }
    return events
  }

  /// Two fingers moved: the midpoint travels, the cursor stays.
  mutating func secondMove(
    first: MirrorGeometry.Point?, second: MirrorGeometry.Point?
  ) -> [MirrorTrackpadEvent] {
    guard twoActive, !twoLifted, let mid = midpoint(first, second) else { return [] }
    let previous = twoLast ?? mid
    twoLast = mid
    let dx = mid.x - previous.x
    let dy = mid.y - previous.y
    if crossed(twoFirstStart, first) || crossed(twoSecondStart, second) { twoMoved = true }
    if twoFirstStart == nil { twoFirstStart = first }
    if twoSecondStart == nil { twoSecondStart = second }
    guard twoMoved, dx != 0 || dy != 0, let at = cursor else { return [] }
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
    startPoint = nil
    moved = false
    twoActive = false
    twoLast = nil
    twoMoved = false
    twoLifted = false
    twoFirstStart = nil
    twoSecondStart = nil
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
    twoFirstStart = nil
    twoSecondStart = nil
    lastPoint = nil
    return events
  }

  /// Cumulative travel from the gesture start, never one sample's delta.
  private func crossed(_ start: MirrorGeometry.Point?, _ current: MirrorGeometry.Point?) -> Bool {
    guard let start, let current else { return false }
    return hypot(current.x - start.x, current.y - start.y) > Self.tapSlop
  }

  private func midpoint(
    _ first: MirrorGeometry.Point?, _ second: MirrorGeometry.Point?
  ) -> MirrorGeometry.Point? {
    guard let first, let second else { return nil }
    return MirrorGeometry.Point(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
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
    guard let pixels else { return MirrorGeometry.lastInterior }
    return MirrorGeometry.interiorLimit(pixels: pixels)
  }
}

/// The mode-change fence in front of one connection's ordered input queue.
///
/// Every input event takes a `Ticket` when it is submitted and is checked
/// again when it is about to reach the wire. A mode change bumps the
/// generation of mode-dependent events (pointer and scroll), so edges still
/// queued from the old mode are dropped instead of arriving late. Keys and
/// text are not mode-dependent: they keep their ticket across the fence, so a
/// held key's up is never discarded. A button that already reached the wire
/// is never stranded: `modeChanged` yields it exactly once, and its release
/// is the only old-mode event still admitted.
struct MirrorInputFence<Press: Equatable> {
  enum Kind { case down, up, other }

  struct Ticket {
    fileprivate let generation: UInt64
    fileprivate let kind: Kind
    fileprivate let key: String
    fileprivate let press: Press?
    fileprivate let release: Bool
    fileprivate let modeDependent: Bool
  }

  private var generation: UInt64 = 0
  private var held: [String: Press] = [:]
  private var heldOrder: [String] = []
  private var releasing: Set<String> = []

  func submit(
    kind: Kind, key: String = "", press: Press? = nil, modeDependent: Bool = true
  ) -> Ticket {
    Ticket(
      generation: generation, kind: kind, key: key, press: press, release: false,
      modeDependent: modeDependent)
  }

  /// The fence's own up for a press `modeChanged` returned.
  func releaseTicket(key: String, press: Press) -> Ticket {
    Ticket(
      generation: generation, kind: .up, key: key, press: press, release: true,
      modeDependent: false)
  }

  /// The commit check. False drops the event: a stale queued edge of a
  /// mode-dependent event, or an up whose down never reached the wire or is
  /// already released here.
  func admits(_ ticket: Ticket) -> Bool {
    if ticket.release { return held[ticket.key] == ticket.press }
    if ticket.modeDependent && ticket.generation != generation { return false }
    if ticket.kind == .up {
      return held[ticket.key] == ticket.press && !releasing.contains(ticket.key)
    }
    return true
  }

  /// The event reached the wire.
  mutating func delivered(_ ticket: Ticket) {
    switch ticket.kind {
    case .down:
      guard let press = ticket.press, !ticket.key.isEmpty else { return }
      if held[ticket.key] == nil { heldOrder.append(ticket.key) }
      held[ticket.key] = press
      releasing.remove(ticket.key)
    case .up:
      guard held[ticket.key] == ticket.press else { return }
      held.removeValue(forKey: ticket.key)
      heldOrder.removeAll { $0 == ticket.key }
      releasing.remove(ticket.key)
    case .other:
      break
    }
  }

  /// A mode change: drop what is queued, return every press still owed an up.
  mutating func modeChanged() -> [(key: String, press: Press)] {
    generation += 1
    var owed: [(key: String, press: Press)] = []
    for key in heldOrder {
      guard let press = held[key], releasing.insert(key).inserted else { continue }
      owed.append((key, press))
    }
    return owed
  }

  /// A new connection: nothing from the old one may be released into it.
  mutating func reset() {
    generation = 0
    held.removeAll()
    heldOrder.removeAll()
    releasing.removeAll()
  }
}
