import Foundation

/// Offline proof for the pointer side of `MirrorControlStroke`'s send
/// scheduling: a move that repeats the position the pointer already holds,
/// and a scroll with no displacement, reserve no wire turn. Down/up edges,
/// real moves, nonzero scrolls, keys and the tap-release flag are untouched,
/// and a closed stroke forwards nothing.
///
/// The synthetic queue cost is the number of writes one gesture offers to the
/// session's serialized wire stream: every forwarded event takes one turn
/// (`wireTurn` in MirrorSession), so duplicates behind a slow write are what
/// makes the next real sample wait. Counts are event counts, never timings.
@main
struct MirrorPointerSendSchedulingProbe {
  private enum Sent: Equatable {
    case pointer(action: String, x: Double, y: Double, tap: Bool)
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    case text(String)
    case key(hidUsage: UInt32, down: Bool, modifiers: UInt32)
  }

  /// What one stroke forwarded, in order, with its flags.
  @MainActor
  private final class Recorder {
    private(set) var sent: [Sent] = []
    private(set) var finishes = 0
    private(set) var tapOnUp = false

    func finish() { finishes += 1 }

    func record(_ event: MirrorInput, _ tapRelease: Bool) {
      switch event {
      case let .pointer(action, x, y):
        sent.append(.pointer(action: action, x: x, y: y, tap: tapRelease))
        if action == "leftUp" || action == "rightUp" { tapOnUp = tapRelease }
      case let .scroll(x, y, dx, dy):
        sent.append(.scroll(x: x, y: y, dx: dx, dy: dy))
      case let .text(text):
        sent.append(.text(text))
      case let .key(hidUsage, down, modifiers):
        sent.append(.key(hidUsage: hidUsage, down: down, modifiers: modifiers))
      }
    }
  }

  /// One stroke fed by the synthetic sample stream, with the offered count.
  @MainActor
  private final class Harness {
    private let recorder: Recorder
    private let stroke: MirrorControlStroke
    private(set) var offered = 0

    var sent: [Sent] { recorder.sent }
    var finishes: Int { recorder.finishes }
    var tapOnUp: Bool { recorder.tapOnUp }

    init(lease: MirrorControlLease) {
      let recorder = Recorder()
      self.recorder = recorder
      stroke = MirrorControlStroke(
        lease: lease,
        write: { event, tap in recorder.record(event, tap) },
        finish: { recorder.finish() })
    }

    func send(_ event: MirrorInput, tapRelease: Bool = false) {
      offered += 1
      stroke.send(event, tapRelease: tapRelease)
    }

    func end() { stroke.end() }
  }

  private static let lease = MirrorControlLease(
    request: "11111111-1111-4111-8111-111111111111",
    display: "22222222-2222-4222-8222-222222222222",
    picture: MirrorPictureGrantTag(
      owner: 7, generation: 3, scope: "55555555-5555-4555-8555-555555555555",
      request: "11111111-1111-4111-8111-111111111111", windowId: nil,
      display: "22222222-2222-4222-8222-222222222222"),
    controlScope: "44444444-4444-4444-8444-444444444444",
    pendingGeneration: "66666666-6666-4666-8666-666666666666",
    grantedGeneration: "77777777-7777-4777-8777-777777777777",
    fence: 9, epoch: 4, focusId: nil)

  @MainActor
  private static func movesCollapse() {
    let harness = Harness(lease: lease)
    let start = MirrorGeometry.Point(x: 0.25, y: 0.25)
    let next = MirrorGeometry.Point(x: 0.26, y: 0.25)
    harness.send(.pointer(action: "leftDown", x: start.x, y: start.y))
    for _ in 0..<9 { harness.send(.pointer(action: "move", x: start.x, y: start.y)) }
    harness.send(.pointer(action: "move", x: next.x, y: next.y))
    for _ in 0..<4 { harness.send(.pointer(action: "move", x: next.x, y: next.y)) }
    // Back to the first position is a real move again.
    harness.send(.pointer(action: "move", x: start.x, y: start.y))
    harness.send(.pointer(action: "leftUp", x: start.x, y: start.y))
    let expected: [Sent] = [
      .pointer(action: "leftDown", x: start.x, y: start.y, tap: false),
      .pointer(action: "move", x: next.x, y: next.y, tap: false),
      .pointer(action: "move", x: start.x, y: start.y, tap: false),
      .pointer(action: "leftUp", x: start.x, y: start.y, tap: false),
    ]
    precondition(harness.offered == 17 && harness.sent == expected, "17 samples collapse to 4 wire writes")
  }

  @MainActor
  private static func emptyScrollsCollapse() {
    let harness = Harness(lease: lease)
    harness.send(.pointer(action: "leftDown", x: 0.5, y: 0.5))
    harness.send(.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0))
    harness.send(.scroll(x: 0.5, y: 0.5, dx: 0.1, dy: 0))
    harness.send(.scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.2))
    // A scroll moves nothing, so the pointer still holds its last position.
    harness.send(.pointer(action: "move", x: 0.5, y: 0.5))
    harness.send(.pointer(action: "leftUp", x: 0.5, y: 0.5))
    let expected: [Sent] = [
      .pointer(action: "leftDown", x: 0.5, y: 0.5, tap: false),
      .scroll(x: 0.5, y: 0.5, dx: 0.1, dy: 0),
      .scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.2),
      .pointer(action: "leftUp", x: 0.5, y: 0.5, tap: false),
    ]
    precondition(harness.offered == 6 && harness.sent == expected, "one zero scroll drops, two real scrolls stay")
  }

  @MainActor
  private static func alternationAndKeysKeepEveryEdge() {
    let harness = Harness(lease: lease)
    harness.send(.pointer(action: "leftDown", x: 0.1, y: 0.1))
    harness.send(.pointer(action: "move", x: 0.2, y: 0.2))
    harness.send(.pointer(action: "move", x: 0.1, y: 0.1))
    harness.send(.pointer(action: "move", x: 0.2, y: 0.2))
    // Two identical key downs are two events: auto-repeat is the host's.
    harness.send(.key(hidUsage: 4, down: true, modifiers: 0))
    harness.send(.key(hidUsage: 4, down: true, modifiers: 0))
    harness.send(.text("hi"))
    harness.send(.pointer(action: "leftUp", x: 0.2, y: 0.2))
    precondition(harness.offered == 8 && harness.sent.count == 8, "alternation, keys and text never collapse")
    precondition(
      harness.sent.filter { if case .key = $0 { return true } else { return false } }.count == 2,
      "repeated key downs stay")
  }

  @MainActor
  private static func tapReleaseRidesTheUp() {
    let harness = Harness(lease: lease)
    harness.send(.pointer(action: "leftDown", x: 0.3, y: 0.3))
    harness.send(.pointer(action: "move", x: 0.3, y: 0.3))
    harness.send(.pointer(action: "leftUp", x: 0.3, y: 0.3), tapRelease: true)
    precondition(harness.offered == 3 && harness.sent.count == 2, "the repeated move drops, the down and up stay")
    precondition(harness.tapOnUp, "the tap-release flag still reaches the up")
  }

  @MainActor
  private static func endedStrokeForwardsNothing() {
    let harness = Harness(lease: lease)
    harness.send(.pointer(action: "leftDown", x: 0.4, y: 0.4))
    harness.end()
    harness.end()
    harness.send(.pointer(action: "move", x: 0.9, y: 0.9))
    harness.send(.key(hidUsage: 40, down: true, modifiers: 0))
    harness.send(.scroll(x: 0.4, y: 0.4, dx: 0.5, dy: 0.5))
    precondition(harness.offered == 4 && harness.sent.count == 1, "a closed stroke forwards nothing")
    precondition(harness.finishes == 1, "finish runs once")
  }

  @MainActor
  static func main() {
    movesCollapse()
    emptyScrollsCollapse()
    alternationAndKeysKeepEveryEdge()
    tapReleaseRidesTheUp()
    endedStrokeForwardsNothing()
    print(
      "PASS mirror pointer send scheduling: 38 synthetic samples -> 19 wire writes, "
        + "no-op moves and empty scrolls dropped, edges/keys/tap-release kept, "
        + "ended stroke silent")
  }
}
