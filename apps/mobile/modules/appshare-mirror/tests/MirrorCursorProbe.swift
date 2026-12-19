import Foundation

// Offline probe for the Mac's pointer shape on the Mirror link: kind 50's
// standard flag pairs with the kind 14 image that follows, a malformed body
// keeps the last shape and publishes nothing, and a retired link clears it.
// No connection is real; the session runs over a probe link.
//
// swiftc sources: see tests/run-probes.sh's session closure; on macOS the
// session needs the lane stubs for AppShareMirrorView and HomeRouteGate.

/// One 1x1 RGBA PNG, made offline: the session decodes it with ImageIO.
private let cursorPNG = Data(
  base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="
)!

@MainActor
private final class ProbeLink: MirrorLink {
  let owner: Int
  private let receive: (MirrorInbound) -> Void

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void) {
    self.owner = owner
    self.receive = receive
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    guard commit({}) else { throw MirrorLiveTransportError.unauthorized }
  }

  func close() async {}

  func message(_ kind: MirrorWireKind, _ payload: Data) {
    receive(MirrorInbound(owner: owner, kind: kind, payload: payload))
  }
}

@MainActor
private final class ProbeTransport: MirrorTransport {
  var links: [ProbeLink] = []

  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    let link = ProbeLink(owner: owner, receive: onMessage)
    links.append(link)
    return link
  }
}

@main
@MainActor
private struct MirrorCursorProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func blob(
    hotspot: (Float, Float) = (0.5, 0.5), size: (Float, Float) = (1, 1), png: Data = cursorPNG
  ) -> Data {
    var data = Data()
    for value in [hotspot.0, hotspot.1, size.0, size.1] {
      withUnsafeBytes(of: value.bitPattern.bigEndian) { data.append(contentsOf: $0) }
    }
    data.append(png)
    return data
  }

  static func main() async throws {
    let session = MirrorSession(viewOnly: true)
    let transport = ProbeTransport()
    session.transport = transport
    let admission = MirrorModuleLifecycle.Admission()
    let selection = MirrorHomeSelection(
      revision: "revision", current: { true }, observe: { _ in {} }, removed: {})
    HomeRouteGate.shared.setInstalled(true)
    defer { HomeRouteGate.shared.setInstalled(false) }
    let attempt = try session.prepareRoute(macId: "A", selection: selection, admission: admission)
    _ = try await session.connectRoute(macId: "A", attempt: attempt, admission: admission)
    let link = transport.links[0]

    var changes = 0
    session.onCursorShapeChanged = { changes += 1 }

    // Kind 50 comes first and says the shape is an app's own.
    link.message(.cursorKind, Data(#"{"standard":false}"#.utf8))
    link.message(.cursorShape, blob())
    check(session.cursorSprite != nil, "a valid shape becomes a sprite")
    check(session.cursorSprite?.size == CGSize(width: 1, height: 1), "the size is the Mac's")
    check(session.cursorSprite?.hotspot == CGPoint(x: 0.5, y: 0.5), "the hotspot is the Mac's")
    check(session.cursorIsStandard == false, "kind 50's flag pairs with the shape")
    check(changes == 1, "one change publishes once")

    // A malformed body keeps the last shape and publishes nothing.
    let kept = session.cursorSprite
    for bad in [Data(), Data([1, 2, 3]), blob(png: Data([0x89, 0x50]))] {
      link.message(.cursorShape, bad)
      check(session.cursorSprite?.size == kept?.size, "a malformed body keeps the last shape")
      check(session.cursorSprite?.hotspot == kept?.hotspot, "a malformed body keeps the tip")
      check(changes == 1, "a malformed body publishes nothing")
    }

    // No kind 50 before a shape is standard, as on the Mac.
    link.message(.cursorShape, blob(size: (2, 3)))
    check(session.cursorIsStandard, "a shape without kind 50 is standard")
    check(changes == 2, "the next valid shape publishes")

    // A link that retires takes the shape with it.
    await session.disconnect(expectedEpoch: session.ownerEpoch)
    check(session.cursorSprite == nil, "a retired link clears the shape")
    check(changes == 3, "the clear publishes once")

    print("PASS mirror cursor: kind 50 pairing, malformed keep-last, retire clear (\(assertions) assertions)")
  }
}
