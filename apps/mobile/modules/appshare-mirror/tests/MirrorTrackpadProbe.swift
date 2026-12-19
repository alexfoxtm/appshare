import Foundation

/// Offline proof for the input-mode gating and the relative Touchpad
/// interpreter: travel, acceleration, clamping, cursor persistence, button
/// balance. No view, session, socket or wire.
@main
struct MirrorTrackpadProbe {
  static func main() {
    gating()
    hardwarePointer()
    seedsAndPersists()
    mouseModeTap()
    travelAndAcceleration()
    clamps()
    dragBalance()
    secondaryClick()
    cumulativeSlop()
    terminalDisplacement()
    secondFingerAfterMovement()
    modeFence()
    print("MIRROR INPUT MODE PROBE: gating, travel, clamp, balance, slop, fence passed")
  }

  private static func fraction(_ x: Double, _ y: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(x: x, y: y)
  }

  private static func pointerActions(_ events: [MirrorTrackpadEvent]) -> [String] {
    events.compactMap {
      guard case let .pointer(action, _, _) = $0 else { return nil }
      return action
    }
  }

  private static func hardwarePointer() {
    var mouse = MirrorHardwarePointer<Int>()
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    let at = fraction(0.25, 0.5), to = fraction(0.5, 0.375)
    func hover(_ raw: MirrorGeometry.Point) {
      _ = mouse.sample(lease: 1, direct: true, raw: raw, picture: picture)
    }
    hover(at)
    hover(to)
    precondition(mouse.take(lease: 1) == to)
    precondition(mouse.take(lease: 1) == nil)
    hover(at)
    hover(fraction(0.25, -0.1))
    precondition(mouse.take(lease: 1) == nil)
    hover(at)
    precondition(mouse.take(lease: 2) == nil)
    hover(at)
    mouse.cancel()
    precondition(mouse.take(lease: 1) == nil)
    _ = mouse.sample(lease: 1, direct: false, raw: at, picture: picture)
    precondition(mouse.take(lease: 1) == nil)
    precondition(mouse.sample(lease: nil, direct: true, raw: at, picture: picture,
                              secondary: true).isEmpty)
    precondition(mouse.sample(lease: 1, direct: false, raw: at, picture: picture,
                              secondary: true) == [
      .pointer(action: "rightDown", fraction: at), .pointer(action: "rightUp", fraction: at)])
    hover(at)
    precondition(mouse.sample(lease: 1, direct: false, raw: at, picture: picture,
                              wheelEnd: to) == [.scroll(x: at.x, y: at.y, dx: 0.25, dy: -0.125)])
    precondition(mouse.take(lease: 1) == nil)
  }

  private static func gating() {
    precondition(
      MirrorInputModeAvailability.available(armed: false, singleWindow: false) == [.directTouch])
    precondition(
      MirrorInputModeAvailability.available(armed: true, singleWindow: false) == [.directTouch, .touchpad])
    precondition(
      MirrorInputModeAvailability.available(armed: true, singleWindow: true) == [.directTouch])
    precondition(
      MirrorInputModeAvailability.effective(requested: .touchpad, armed: false, singleWindow: false)
        == .directTouch)
    precondition(
      MirrorInputModeAvailability.effective(requested: .touchpad, armed: true, singleWindow: false)
        == .touchpad)
    precondition(
      MirrorInputModeAvailability.effective(requested: .touchpad, armed: true, singleWindow: true)
        == .directTouch)
    precondition(MirrorInputMode(wire: "relative") == .directTouch)
    let snapshot = MirrorInputModeAvailability.snapshot(
      requested: .touchpad, armed: false, singleWindow: false)
    precondition(snapshot["mode"] as? String == "directTouch")
    precondition(snapshot["requested"] as? String == "touchpad")
    precondition(snapshot["available"] as? [String] == ["directTouch"])
  }

  private static func seedsAndPersists() {
    var trackpad = MirrorTrackpadInterpreter()
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    let begin = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    // The first touch seeds the cursor and tells the Mac where it is.
    precondition(pointerActions(begin) == ["move"])
    guard case let .pointer(_, moved, _) = begin.first else { fatalError("no move") }
    precondition(moved == fraction(0.5, 0.5))
    let tap = trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.1)
    precondition(pointerActions(tap) == ["leftDown", "leftUp"])
    guard case let .pointer("leftUp", at, isTap) = tap.last else { fatalError("no tap") }
    precondition(at == fraction(0.5, 0.5) && isTap)
    _ = trackpad.begin(raw: fraction(0.1, 0.1), picture: picture, time: 2)
    let second = trackpad.end(raw: fraction(0.1, 0.1), picture: picture, time: 2.1)
    guard case let .pointer(_, kept, _) = second.first else { fatalError("no tap") }
    precondition(kept == fraction(0.5, 0.5))
  }

  /// A mouse-mode tap is a click, never a swallowed gesture: the seed move
  /// carries the cursor, then the paired down/up marks its release as the tap.
  private static func mouseModeTap() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var trackpad = MirrorTrackpadInterpreter()
    let begin = trackpad.begin(raw: fraction(0.25, 0.75), picture: picture, time: 0)
    precondition(pointerActions(begin) == ["move"])
    let tap = trackpad.end(raw: fraction(0.25, 0.75), picture: picture, time: 0.1)
    precondition(pointerActions(tap) == ["leftDown", "leftUp"])
    guard case let .pointer("leftUp", at, isTap) = tap.last else { fatalError("no tap release") }
    precondition(at == fraction(0.25, 0.75) && isTap)
    // A stroke that really moved is still no tap: only the release flag changed.
    _ = trackpad.begin(raw: fraction(0.3, 0.5), picture: picture, time: 1)
    _ = trackpad.move(raw: fraction(0.4, 0.5), picture: picture, time: 1.1)
    precondition(pointerActions(trackpad.end(raw: fraction(0.4, 0.5), picture: picture, time: 1.2))
      .isEmpty)
  }

  private static func travelAndAcceleration() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var slow = MirrorTrackpadInterpreter()
    _ = slow.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    _ = slow.move(raw: fraction(0.6, 0.5), picture: picture, time: 1)
    let slowTravel = slow.cursor!.x - 0.5

    var fast = MirrorTrackpadInterpreter()
    _ = fast.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    _ = fast.move(raw: fraction(0.6, 0.5), picture: picture, time: 0.01)
    let fastTravel = fast.cursor!.x - 0.5

    precondition(slowTravel >= 0.1)
    precondition(
      slowTravel
        <= 0.1 * MirrorTrackpadInterpreter.travel * MirrorTrackpadInterpreter.maxAcceleration)
    precondition(fastTravel > slowTravel)
  }

  private static func clamps() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var trackpad = MirrorTrackpadInterpreter()
    _ = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    _ = trackpad.move(raw: fraction(50, 50), picture: picture, time: 1)
    precondition(abs(trackpad.cursor!.x - 0.995) < 1e-9)
    precondition(abs(trackpad.cursor!.y - 0.995) < 1e-9)
    _ = trackpad.move(raw: fraction(-50, -50), picture: picture, time: 2)
    precondition(trackpad.cursor! == fraction(0, 0))
  }

  private static func dragBalance() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var trackpad = MirrorTrackpadInterpreter()
    _ = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    precondition(pointerActions(trackpad.hold(picture: picture)) == ["leftDown"])
    precondition(
      pointerActions(trackpad.move(raw: fraction(0.6, 0.5), picture: picture, time: 1)) == ["move"])
    precondition(
      pointerActions(trackpad.end(raw: fraction(0.6, 0.5), picture: picture, time: 1.1))
        == ["leftUp"])
    precondition(trackpad.cancel().isEmpty)

    _ = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 2)
    _ = trackpad.hold(picture: picture)
    precondition(pointerActions(trackpad.cancel()) == ["leftUp"])
    precondition(trackpad.cancel().isEmpty)
  }

  private static func secondaryClick() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var trackpad = MirrorTrackpadInterpreter()
    _ = trackpad.begin(raw: fraction(0.4, 0.4), picture: picture, time: 0)
    _ = trackpad.secondDown(
      first: fraction(0.55, 0.5), second: fraction(0.65, 0.5), picture: picture, time: 0.1)
    trackpad.partialLift()
    let tap = trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.2)
    precondition(pointerActions(tap) == ["rightDown", "rightUp"])

    _ = trackpad.begin(raw: fraction(0.4, 0.4), picture: picture, time: 1)
    _ = trackpad.secondDown(
      first: fraction(0.55, 0.5), second: fraction(0.65, 0.5), picture: picture, time: 1.1)
    let scroll = trackpad.secondMove(first: fraction(0.6, 0.5), second: fraction(0.7, 0.5))
    guard case let .scroll(x, y, dx, dy) = scroll.first else { fatalError("no scroll") }
    precondition(abs(dx - 0.05) < 1e-9 && abs(dy) < 1e-9)
    precondition(abs(x - 0.4) < 1e-9 && abs(y - 0.4) < 1e-9)
    precondition(pointerActions(trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 1.2)).isEmpty)
  }

  /// Every sample under the slop, the sum over it: still a drag, not a tap.
  private static func cumulativeSlop() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    let step = MirrorTrackpadInterpreter.tapSlop * 0.6
    var one = MirrorTrackpadInterpreter()
    _ = one.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    for index in 1...3 {
      _ = one.move(
        raw: fraction(0.5 + step * Double(index), 0.5), picture: picture, time: Double(index))
    }
    precondition(
      pointerActions(one.end(raw: fraction(0.5 + step * 3, 0.5), picture: picture, time: 5))
        .isEmpty)

    var two = MirrorTrackpadInterpreter()
    _ = two.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    _ = two.secondDown(
      first: fraction(0.4, 0.5), second: fraction(0.6, 0.5), picture: picture, time: 0.1)
    for index in 1...3 {
      let drift = step * Double(index)
      _ = two.secondMove(
        first: fraction(0.4 - drift, 0.5), second: fraction(0.6 + drift, 0.5))
    }
    two.partialLift()
    precondition(
      pointerActions(two.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.2)).isEmpty)
  }

  /// The lift carries the last sample: no MOVE is needed to disqualify a tap.
  private static func terminalDisplacement() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var trackpad = MirrorTrackpadInterpreter()
    _ = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    precondition(
      pointerActions(
        trackpad.end(
          raw: fraction(0.5 + MirrorTrackpadInterpreter.tapSlop * 2, 0.5),
          picture: picture, time: 0.1)
      ).isEmpty)
  }

  /// A drag or slop the first finger already confirmed is not a two-finger tap.
  private static func secondFingerAfterMovement() {
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var drag = MirrorTrackpadInterpreter()
    _ = drag.begin(raw: fraction(0.4, 0.4), picture: picture, time: 0)
    _ = drag.hold(picture: picture)
    _ = drag.secondDown(
      first: fraction(0.5, 0.5), second: fraction(0.6, 0.5), picture: picture, time: 0.6)
    drag.partialLift()
    precondition(
      pointerActions(drag.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.7)).isEmpty)

    var slop = MirrorTrackpadInterpreter()
    _ = slop.begin(raw: fraction(0.4, 0.4), picture: picture, time: 0)
    _ = slop.move(
      raw: fraction(0.4 + MirrorTrackpadInterpreter.tapSlop * 2, 0.4), picture: picture, time: 0.1)
    _ = slop.secondDown(
      first: fraction(0.5, 0.5), second: fraction(0.6, 0.5), picture: picture, time: 0.2)
    slop.partialLift()
    precondition(
      pointerActions(slop.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.3)).isEmpty)
  }

  /// A mode change drops queued edges and releases a delivered press once.
  private static func modeFence() {
    var fence = MirrorInputFence<String>()
    let down = fence.submit(kind: .down, key: "leftUp", press: "press-A")
    let move = fence.submit(kind: .other)
    precondition(fence.admits(down))
    fence.delivered(down)
    precondition(fence.admits(move))
    let owed = fence.modeChanged()
    precondition(owed.count == 1 && owed[0].key == "leftUp" && owed[0].press == "press-A")
    precondition(!fence.admits(move))
    precondition(fence.modeChanged().isEmpty)

    let release = fence.releaseTicket(key: "leftUp", press: "press-A")
    precondition(fence.admits(release))
    precondition(!fence.admits(fence.submit(kind: .up, key: "leftUp", press: "press-A")))
    fence.delivered(release)
    precondition(!fence.admits(fence.submit(kind: .up, key: "leftUp", press: "press-A")))

    var fresh = MirrorInputFence<String>()
    let queued = fresh.submit(kind: .down, key: "leftUp", press: "press-B")
    precondition(fresh.modeChanged().isEmpty)
    precondition(!fresh.admits(queued))

    // A held key is not mode-dependent: its queued up survives the fence.
    var keys = MirrorInputFence<String>()
    let keyDown = keys.submit(kind: .other, modeDependent: false)
    precondition(keys.admits(keyDown))
    keys.delivered(keyDown)
    let keyUp = keys.submit(kind: .other, modeDependent: false)
    let pointerMove = keys.submit(kind: .other)
    precondition(keys.modeChanged().isEmpty)
    precondition(keys.admits(keyUp))
    precondition(!keys.admits(pointerMove))
  }
}
