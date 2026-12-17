import Foundation

// The one granted window's app and title can change while its grant and
// picture stay the same. The share follows every accepted list and frame, and
// refreshing it never re-grants the picture or mints a new frame id. No
// connection is real; the session runs over a probe link.
//
// swiftc sources: see tests/run-probes.sh's session closure; on macOS the
// session needs the lane stubs for AppShareMirrorView and HomeRouteGate.

@MainActor
private final class Signal {
  private var ready = false
  private var waiter: CheckedContinuation<Void, Never>?

  func wait() async {
    if !ready { await withCheckedContinuation { waiter = $0 } }
  }

  func fire() {
    ready = true
    waiter?.resume()
    waiter = nil
  }
}

@MainActor
private final class ProbeLink: MirrorLink {
  let owner: Int
  private let receive: (MirrorInbound) -> Void
  var didWrite: ((MirrorWireKind, Data?) -> Void)?

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void) {
    self.owner = owner
    self.receive = receive
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    guard commit({ didWrite?(kind, payload) }) else { throw MirrorLiveTransportError.unauthorized }
  }

  func close() async {}

  func list(_ json: String) {
    receive(MirrorInbound(owner: owner, kind: .windowList, payload: Data(json.utf8)))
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

/// The one granted window's app and title can change while its grant and
/// picture stay the same. The share must follow every accepted list and frame,
/// and refreshing it must never re-grant the picture or mint a new frame id.
@main
@MainActor
struct MirrorWindowTitleProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func fixture(
    launch: String, generation: String, app: String = "Fixture", title: String? = nil,
    request: String? = nil, scope: String? = nil, choices: Bool = false, offered: Bool = false
  ) -> String {
    let mac = """
      "macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"\(launch)"
      """
    if offered {
      return """
        {\(mac),"active":{"none":{}},"windows":[],"viewerModes":{"generation":"\(generation)",
          "offered":["mirror","windows"],"singleWindow":{"version":2,"phase":"offered"}}}
        """
    }
    if choices {
      return """
        {\(mac),"active":{"none":{}},"windows":[],"viewerModes":{"generation":"\(generation)",
          "offered":["windows"],"singleWindow":{"version":2,"phase":"pending","request":"\(request!)",
            "choices":[{"id":"\(scope!)","app":"Fixture","title":"\(title!)"}]}}}
        """
    }
    return """
      {\(mac),"active":{"window":{"_0":71}},"windows":[{"id":71,"title":"\(title!)",
        "appName":"\(app)","bundleID":"example.fixture","width":640,"height":480}],
       "viewerModes":{"generation":"\(generation)","offered":["windows"],"active":"windows",
        "singleWindow":{"version":2,"phase":"granted","request":"\(request!)",
          "windowId":71,"pictureScope":"\(scope!)"}}}
      """
  }

  static func main() async throws {
    let launch = "70000000-0000-4000-8000-000000000007"
    let request = "10000000-0000-4000-8000-000000000001"
    let waiting = "20000000-0000-4000-8000-000000000002"
    let generation = "30000000-0000-4000-8000-000000000003"
    let scope = "60000000-0000-4000-8000-000000000006"
    let fresh = "50000000-0000-4000-8000-000000000005"
    let fresher = "80000000-0000-4000-8000-000000000008"
    let size = MirrorGeometry.Size(width: 640, height: 480)
    let bigger = MirrorGeometry.Size(width: 1280, height: 960)

    let session = MirrorSession(viewOnly: true)
    let transport = ProbeTransport()
    session.transport = transport
    var bindingUpdates: [MirrorSession.PictureGrant?] = []
    check(session.installPictureBinding { grant in
      bindingUpdates.append(grant)
      return true
    }, "The probe owns the picture binding")
    let admission = MirrorModuleLifecycle.Admission()
    let selection = MirrorHomeSelection(
      revision: "revision", current: { true }, observe: { _ in {} }, removed: {})
    HomeRouteGate.shared.setInstalled(true)
    defer { HomeRouteGate.shared.setInstalled(false) }
    let attempt = try session.prepareRoute(macId: "A", selection: selection, admission: admission)
    _ = try await session.connectRoute(macId: "A", attempt: attempt, admission: admission)
    let link = transport.links[0]
    link.list(fixture(launch: launch, generation: request, offered: true))
    let focus = MirrorRouteFocus(macId: "A")

    let requestWritten = Signal()
    link.didWrite = { kind, _ in if kind == .viewerModeRequest { requestWritten.fire() } }
    let start = Task {
      try await session.shareMacWindow(
        expectedOwner: attempt, focus: focus, isAppActive: { true })
    }
    await requestWritten.wait()
    link.list(fixture(launch: launch, generation: waiting, title: "Approved sample", request: request, scope: scope, choices: true))
    let choiceWritten = Signal()
    link.didWrite = { kind, payload in
      // The artwork ask is kind 202 too: only the pick's own payload counts.
      let text = payload.flatMap { String(data: $0, encoding: .utf8) }
      if kind == .windowPicker, text?.contains(scope) == true { choiceWritten.fire() }
    }
    let choose = Task {
      try await session.shareWindow(
        offerId: request, choiceId: scope, expectedOwner: attempt, focus: focus, isAppActive: { true })
    }
    await choiceWritten.wait()
    link.list(fixture(launch: launch, generation: generation, title: "Approved sample", request: request, scope: scope))
    try await choose.value
    let grant = session.pictureGrant(owner: link.owner)
    check(grant?.windowId == 71, "The Mac granted the chosen window")
    check(bindingUpdates.compactMap { $0 }.count == 1, "One grant was installed")

    check(session.surfaceAccepted(grant!, sequence: 1, size: size), "The first frame is accepted")
    try await start.value
    let frameId = session.lastFrame?.id
    check(session.share == .sharingWindow(app: "Fixture", title: "Approved sample", picture: size),
      "The first frame publishes the window share")

    // Same grant, same picture, new app and title: the list refreshes the share.
    link.list(fixture(
      launch: launch, generation: fresh, app: "Fixture Editor", title: "Draft two",
      request: request, scope: scope))
    check(session.share == .sharingWindow(app: "Fixture Editor", title: "Draft two", picture: size),
      "A title change refreshes the published share")
    check(session.pictureGrant(owner: link.owner) == grant, "The title change keeps the grant")
    check(session.lastFrame?.id == frameId, "The title change keeps the frame id")
    check(session.lastFrame?.size == size, "The title change keeps the picture size")
    check(bindingUpdates.compactMap { $0 }.count == 1, "The title change installs no new grant")

    // A same-size frame refreshes nothing and resets nothing.
    var resizes: [(Int, MirrorGeometry.Size)] = []
    session.onPictureSizeChanged = { resizes.append(($0, $1)) }
    check(session.surfaceAccepted(grant!, sequence: 2, size: size), "A same-size frame is accepted")
    check(session.share == .sharingWindow(app: "Fixture Editor", title: "Draft two", picture: size),
      "A same-size frame keeps the share")
    check(resizes.isEmpty, "A same-size frame reports no resize")

    // A resized frame carries the newest title, not the one at first frame.
    link.list(fixture(
      launch: launch, generation: fresher, app: "Fixture Editor", title: "Draft three",
      request: request, scope: scope))
    check(session.surfaceAccepted(grant!, sequence: 3, size: bigger), "A resized frame is accepted")
    check(session.share == .sharingWindow(app: "Fixture Editor", title: "Draft three", picture: bigger),
      "A resized frame carries the newest title")
    check(resizes.count == 1 && resizes[0].0 == frameId && resizes[0].1 == bigger,
      "The resize keeps its frame id and reports once")
    check(session.pictureGrant(owner: link.owner) == grant, "The resize keeps the grant")
    check(session.lastFrame?.id == frameId, "The resize keeps the frame id")

    print("WINDOW TITLE PROBE: \(assertions) assertions passed")
  }
}
