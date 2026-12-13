import Foundation

/// Offline proof for the input-mode gating and the relative Touchpad
/// interpreter: travel, acceleration, clamping, cursor persistence, button
/// balance. No view, session, socket or wire.
@main
struct MirrorTrackpadProbe {
  static func main() {
    gating()
    seedsAndPersists()
    travelAndAcceleration()
    clamps()
    dragBalance()
    secondaryClick()
    print("MIRROR INPUT MODE PROBE: gating, travel, clamp, balance passed")
  }

  private static func fraction(_ x: Double, _ y: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(x: x, y: y)
  }

  private static func pointerActions(_ events: [MirrorTrackpadEvent]) -> [String] {
    events.compactMap {
      guard case let .pointer(action, _) = $0 else { return nil }
      return action
    }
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
    _ = trackpad.begin(raw: fraction(0.5, 0.5), picture: picture, time: 0)
    let tap = trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.1)
    precondition(pointerActions(tap) == ["leftDown", "leftUp"])
    guard case let .pointer(_, at) = tap.first else { fatalError("no tap") }
    precondition(at == fraction(0.5, 0.5))
    _ = trackpad.begin(raw: fraction(0.1, 0.1), picture: picture, time: 2)
    let second = trackpad.end(raw: fraction(0.1, 0.1), picture: picture, time: 2.1)
    guard case let .pointer(_, kept) = second.first else { fatalError("no tap") }
    precondition(kept == fraction(0.5, 0.5))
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
    _ = trackpad.secondDown(mid: fraction(0.6, 0.5), picture: picture, time: 0.1)
    trackpad.partialLift()
    let tap = trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 0.2)
    precondition(pointerActions(tap) == ["rightDown", "rightUp"])

    _ = trackpad.begin(raw: fraction(0.4, 0.4), picture: picture, time: 1)
    _ = trackpad.secondDown(mid: fraction(0.6, 0.5), picture: picture, time: 1.1)
    let scroll = trackpad.secondMove(mid: fraction(0.65, 0.5))
    guard case let .scroll(x, y, dx, dy) = scroll.first else { fatalError("no scroll") }
    precondition(abs(dx - 0.05) < 1e-9 && abs(dy) < 1e-9)
    precondition(abs(x - 0.4) < 1e-9 && abs(y - 0.4) < 1e-9)
    precondition(pointerActions(trackpad.end(raw: fraction(0.5, 0.5), picture: picture, time: 1.2)).isEmpty)
  }
}
