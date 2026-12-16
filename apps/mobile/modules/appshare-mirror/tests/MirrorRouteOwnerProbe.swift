import Foundation

@MainActor
private final class RouteSignal {
  private var fired = false
  private var waiter: CheckedContinuation<Void, Never>?

  func wait() async {
    if !fired { await withCheckedContinuation { waiter = $0 } }
  }

  func fire() {
    fired = true
    waiter?.resume()
    waiter = nil
  }
}

@MainActor
private final class RouteLink: MirrorLink {
  let closing = RouteSignal()
  var wrote = RouteSignal()
  let enteredWrite = RouteSignal()
  var holdWrite: RouteSignal?
  var writeCount = 0
  var lastRequest: Data?
  var choiceCount = 0
  var lastChoice: Data?
  let owner: Int
  let receive: (MirrorInbound) -> Void
  var goodbye: ((MirrorGoodbye) -> Void)?
  var holdClose: RouteSignal?
  var closes = 0

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void) {
    self.owner = owner
    self.receive = receive
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    if kind == .viewerModeRequest, let holdWrite {
      enteredWrite.fire()
      await holdWrite.wait()
    }
    guard commit({
      if kind == .viewerModeRequest {
        lastRequest = payload
        writeCount += 1
        wrote.fire()
      }
      if kind == .windowPicker, let payload,
        (try? JSONSerialization.jsonObject(with: payload) as? NSDictionary)?["action"] as? String == "choose" {
        lastChoice = payload
        choiceCount += 1
      }
    }) else { throw MirrorLiveTransportError.unauthorized }
  }

  func offerScreen() {
    list(#"{"macName":"Fixture","windows":[],"viewerModes":{"generation":"11111111-1111-4111-8111-111111111111","offered":["mirror"]}}"#)
  }

  func grantScreen() {
    list(#"{"macName":"Fixture","windows":[],"viewerModes":{"generation":"22222222-2222-4222-8222-222222222222","offered":["mirror"],"active":"mirror","mirror":{"displays":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"Fixture"}],"display":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","canControl":false,"pictureScope":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}}}"#)
  }

  func list(_ json: String) {
    receive(MirrorInbound(owner: owner, kind: .windowList, payload: Data(json.utf8)))
  }

  func close() async {
    closing.fire()
    await holdClose?.wait()
    closes += 1
  }
}

@MainActor
private final class RouteTransport: MirrorTransport {
  var links: [RouteLink] = []
  var opening = RouteSignal()
  var holdOpen: RouteSignal?
  var refusal: MirrorModuleError?
  var revisions: [String?] = []

  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    revisions.append(selection?.revision)
    let link = RouteLink(owner: owner, receive: onMessage)
    link.goodbye = onClose
    links.append(link)
    opening.fire()
    await holdOpen?.wait()
    if let refusal { throw refusal }
    return link
  }
}

@main
@MainActor
struct MirrorRouteOwnerProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func mainPath() async throws {
    let session = MirrorSession()
    let transport = RouteTransport()
    session.transport = transport
    let selected = MirrorHomeSelection(revision: "first", current: { true }, observe: { _ in {} }, removed: {})
    let first = try session.prepareRoute(macId: "A", selection: selected)
    _ = try await session.connectRoute(macId: "A", attempt: first)
    check(session.ownerToken == first, "A exposes its exact admitted owner")
    check(transport.revisions == ["first"], "The admitted attempt supplies its own immutable revision")

    do {
      _ = try await session.connect(macId: "A", macName: "A")
      preconditionFailure("An unversioned connect replaced the selected route")
    } catch let failure as MirrorModuleError {
      check(failure.code == "homeRouteUnavailable" && session.ownerToken == first &&
        transport.links.count == 1 && transport.links[0].closes == 0, "Unversioned connect leaves the live route untouched")
    }

    let oldLink = transport.links[0]
    oldLink.offerScreen()
    do {
      try await session.shareScreen(displayId: nil)
      preconditionFailure("Unscoped share reached Home")
    } catch let failure as MirrorModuleError {
      check(failure.code == "cancelled" && session.ownerToken == first && oldLink.writeCount == 0,
        "A Home share needs both focus and owner")
    }
    let hold = RouteSignal()
    oldLink.holdClose = hold
    let close = Task { await session.disconnectRoute(first) }
    await oldLink.closing.wait()
    check(session.ownerToken == nil && oldLink.closes == 0, "A retires immediately and waits for its close")

    let replacement = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: replacement)
    let newLink = transport.links[1]
    check(session.ownerToken == replacement && replacement != first, "Same-Mac replacement gets a new owner")

    newLink.offerScreen()
    do {
      try await session.shareScreen(displayId: nil, expectedOwner: first)
      preconditionFailure("A stale choice reached the same-Mac replacement")
    } catch let failure as MirrorModuleError {
      check(failure.code == "superseded", "Replacement rejects the retired owner's share choice")
    }
    check(session.ownerToken == replacement && newLink.closes == 0, "Stale choice leaves the replacement intact")
    let auto = MirrorStreamPreferences(maxFrameRate: 0, maxStreamLongEdge: 0)!
    let blurred = MirrorRouteFocus(macId: "A")
    let holdWrite = RouteSignal()
    newLink.holdWrite = holdWrite
    let delayedShare = Task {
      try await session.shareScreen(displayId: nil, preferences: auto, expectedOwner: replacement, focus: blurred)
    }
    await newLink.enteredWrite.wait()
    blurred.retire()
    let refocused = MirrorRouteFocus(macId: "A")
    newLink.holdWrite = nil
    holdWrite.fire()
    do {
      try await delayedShare.value
      preconditionFailure("A held request committed after blur and refocus")
    } catch let failure as MirrorModuleError {
      check(failure.code == "cancelled", "The final handoff rejects the retired focus before actor cleanup")
    }
    check(newLink.writeCount == 0 && session.ownerToken == replacement && newLink.closes == 0,
      "Blur leaves the connection intact and sends no request")

    let foreignFocus = MirrorRouteFocus(macId: "B")
    for (focus, code) in [(blurred, "cancelled"), (foreignFocus, "superseded")] {
      do {
        try await session.shareScreen(displayId: nil, preferences: auto, expectedOwner: replacement, focus: focus)
        preconditionFailure("A retired focus or foreign peer was admitted")
      } catch let failure as MirrorModuleError {
        check(failure.code == code, "Admission rejects the retired focus and the wrong peer")
      }
    }

    let share = Task {
      try await session.shareScreen(displayId: nil, preferences: auto, expectedOwner: replacement, focus: refocused)
    }
    await newLink.wrote.wait()
    check(newLink.writeCount == 1, "The new focus can use the original unspent offer")
    refocused.retire()
    session.retireRouteFocus(refocused)
    newLink.grantScreen()
    let grant = session.pictureGrant(owner: newLink.owner)!
    let size = MirrorGeometry.Size(width: 640, height: 480)
    let staleGrant = MirrorSession.PictureGrant(owner: grant.owner, generation: grant.generation - 1, scope: grant.scope)
    check(!session.surfaceAccepted(staleGrant, sequence: 1, size: size), "A retired generation cannot confirm pixels")
    check(session.surfaceAccepted(grant, sequence: 1, size: size), "The exact grant can finish the already committed share")
    try await share.value

    let finalFocus = MirrorRouteFocus(macId: "A")
    newLink.wrote = RouteSignal()
    let regrant = Task {
      try await session.shareScreen(displayId: nil, preferences: auto, expectedOwner: replacement, focus: finalFocus)
    }
    await newLink.wrote.wait()

    await session.releaseRoute(first)
    await session.stopSharingRoute(first)
    await session.disconnectRoute(first)
    hold.fire()
    await close.value
    check(oldLink.closes == 1 && newLink.closes == 0, "Old release, Stop and Disconnect affect only A")
    check(session.ownerToken == replacement, "The held close cannot publish over a replacement")

    await session.stopSharingRoute(replacement)
    do {
      try await regrant.value
      preconditionFailure("Stop left a pending regrant running")
    } catch let failure as MirrorModuleError {
      check(failure.code == "cancelled", "Current owner Stop settles its pending share")
    }
    await session.disconnectRoute(replacement)
    check(session.ownerToken == nil && newLink.closes == 1, "Current owner closes exactly once")
  }

  private static func homeFailurePath() async throws {
    let lifecycle = MirrorModuleLifecycle()
    let module = UUID()
    lifecycle.activate(module)
    let admission = try lifecycle.admission(for: module).get()
    let session = MirrorSession()
    let transport = RouteTransport()
    session.transport = transport
    func read(_ attempt: String) -> String? {
      session.currentHomeRouteFailure(macId: "A", attempt: attempt, admission: admission)
    }

    var prior = ""
    for refusal in [MirrorModuleError.homePinMismatch, .homeIdentityUnavailable, .homeRouteAmbiguous,
                    .homeRouteUnavailable, .timeout, .cancelled] {
      let expected = ["homePinMismatch", "homeIdentityUnavailable", "homeRouteAmbiguous"]
        .contains(refusal.code) ? refusal.code : nil
      let attempt = try session.prepareRoute(macId: "A", admission: admission)
      transport.refusal = refusal
      transport.opening = RouteSignal()
      let hold = RouteSignal()
      transport.holdOpen = hold
      var observed = false
      session.onConnection = { state in
        if case .closed("A", let reason, _, false) = state {
          observed = true
          check(reason == refusal.connectionReason && session.ownerToken == nil, "Ownerless terminal")
          check(read(attempt) == expected, "Published with the close before promise settlement")
        } else {
          check(read(attempt) == nil && read(prior) == nil, "A new opening retires the old refusal")
        }
      }
      let dial = Task { try await session.connectRoute(macId: "A", attempt: attempt, admission: admission) }
      await transport.opening.wait()
      check(read(attempt) == nil && session.ownerToken == attempt, "No diagnosis during open")
      hold.fire()
      transport.holdOpen = nil
      do {
        _ = try await dial.value
        preconditionFailure("A failed route connected")
      } catch let failure as MirrorModuleError {
        check(failure.code == refusal.code && observed, "Original rejection survives")
      }
      session.onConnection = nil
      check(read(attempt) == expected && read(prior) == nil, "Only the latest consumed attempt")
      check(session.currentHomeRouteFailure(macId: "B", attempt: attempt, admission: admission) == nil,
        "Wrong Mac")
      check(session.currentHomeRouteFailure(macId: "A", attempt: attempt, admission: .init()) == nil,
        "Wrong ticket")
      let unused = try session.prepareRoute(macId: "A", admission: admission)
      await session.releaseRoute(unused)
      await session.releaseRoute(prior)
      transport.links.last?.grantScreen()
      check(read(attempt) == expected && read(unused) == nil && session.ownerToken == nil,
        "A losing reservation, stale release and delayed grant cannot change the terminal")
      if refusal == .homeRouteAmbiguous {
        await session.releaseRoute(attempt)
        check(read(attempt) == nil, "An exact release forgets the diagnosis")
      }
      prior = attempt
    }

    let attempt = try session.prepareRoute(macId: "A", admission: admission)
    transport.refusal = .homePinMismatch
    _ = try? await session.connectRoute(macId: "A", attempt: attempt, admission: admission)
    check(read(attempt) == "homePinMismatch", "Failure before background")
    lifecycle.enterBackground(module)
    lifecycle.enterForeground(module)
    let next = try lifecycle.admission(for: module).get()
    check(session.currentHomeRouteFailure(macId: "A", attempt: attempt, admission: next) == nil,
      "Fresh foreground admission cannot see a prior failure")
    session.retireEndedAdmission()
    check(read(attempt) == nil, "Ended admission discarded")
  }

  private static func failurePath() async throws {
    let session = MirrorSession()
    let transport = RouteTransport()
    session.transport = transport
    let revoked = MirrorHomeSelection(revision: "old", current: { false }, observe: { _ in {} }, removed: {})
    do {
      _ = try session.prepareRoute(macId: "A", selection: revoked)
      preconditionFailure("A revoked revision was reserved")
    } catch let failure as MirrorModuleError {
      check(failure.code == "homeRouteUnavailable" && transport.links.isEmpty, "Revoked before preparation")
    }
    let released = try session.prepareRoute(macId: "A")
    await session.releaseRoute(released)
    for _ in 0..<32 {
      let newer = try session.prepareRoute(macId: "A")
      await session.releaseRoute(newer)
    }
    for _ in 0..<2 {
      do {
        _ = try await session.connectRoute(macId: "A", attempt: released)
        preconditionFailure("Released token was accepted")
      } catch let failure as MirrorModuleError {
        check(failure.code == "cancelled", "Released token cannot be revived or replayed")
      }
    }
    check(transport.links.isEmpty, "Pre-admission release never opens a link")

    let pending = try session.prepareRoute(macId: "A")
    let hold = RouteSignal()
    transport.holdOpen = hold
    let opening = Task { try await session.connectRoute(macId: "A", attempt: pending) }
    await transport.opening.wait()
    let contender = try session.prepareRoute(macId: "A")
    do {
      _ = try await session.connectRoute(macId: "A", attempt: contender)
      preconditionFailure("A second route replaced a live owner")
    } catch let failure as MirrorModuleError {
      check(failure.code == "superseded", "An opening owner excludes a competing route")
    }
    check(session.ownerToken == pending && transport.links.count == 1, "Live owner stays intact")
    await session.releaseRoute(pending)
    hold.fire()
    do {
      _ = try await opening.value
      preconditionFailure("A released open finished successfully")
    } catch let failure as MirrorModuleError {
      check(failure.code == "superseded", "Late open cannot revive a released owner")
    }
    check(session.ownerToken == nil && transport.links[0].closes == 1, "Late opened link is closed once")
  }

  private struct WindowPackets {
    let offer: String
    let waiting: String
    let approved: String
    let freshOffer: String
    let request: String
    let hello: String
    let sibling: String
  }

  private static let vectors = [
    WindowPackets(
      offer: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"70000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"10000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"singleWindow":{"version":1,"phase":"offered"}}}"#,
      waiting: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"70000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"20000000-0000-4000-8000-000000000002","offered":["windows"],"singleWindow":{"version":1,"phase":"pending","request":"10000000-0000-4000-8000-000000000001"}}}"#,
      approved: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"70000000-0000-4000-8000-000000000007","active":{"window":{"_0":71}},"windows":[{"id":71,"title":"Approved sample","appName":"Fixture","bundleID":"example.fixture","width":640,"height":480}],"viewerModes":{"generation":"30000000-0000-4000-8000-000000000003","offered":["windows"],"singleWindow":{"version":1,"phase":"granted","request":"10000000-0000-4000-8000-000000000001","windowId":71,"pictureScope":"40000000-0000-4000-8000-000000000004"},"active":"windows"}}"#,
      freshOffer: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"70000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"50000000-0000-4000-8000-000000000005","offered":["mirror","windows"],"singleWindow":{"version":1,"phase":"offered"}}}"#,
      request: #"{"mode":"windows","generation":"10000000-0000-4000-8000-000000000001","singleWindow":1}"#,
      hello: #"{"appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture","viewerModes":1,"singleWindow":1}"#,
      sibling: #"{"id":72,"title":"Sibling sample","appName":"Fixture","bundleID":"example.fixture","width":640,"height":480}"#),
    WindowPackets(
      offer: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"f0000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"a0000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"singleWindow":{"version":1,"phase":"offered"}}}"#,
      waiting: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"f0000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"b0000000-0000-4000-8000-000000000002","offered":["windows"],"singleWindow":{"version":1,"phase":"pending","request":"a0000000-0000-4000-8000-000000000001"}}}"#,
      approved: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"f0000000-0000-4000-8000-000000000007","active":{"window":{"_0":71}},"windows":[{"id":71,"title":"Approved sample","appName":"Fixture","bundleID":"example.fixture","width":640,"height":480}],"viewerModes":{"generation":"c0000000-0000-4000-8000-000000000003","offered":["windows"],"singleWindow":{"version":1,"phase":"granted","request":"a0000000-0000-4000-8000-000000000001","windowId":71,"pictureScope":"d0000000-0000-4000-8000-000000000004"},"active":"windows"}}"#,
      freshOffer: #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"f0000000-0000-4000-8000-000000000007","active":{"none":{}},"windows":[],"viewerModes":{"generation":"e0000000-0000-4000-8000-000000000005","offered":["mirror","windows"],"singleWindow":{"version":1,"phase":"offered"}}}"#,
      request: #"{"mode":"windows","generation":"a0000000-0000-4000-8000-000000000001","singleWindow":1}"#,
      hello: #"{"appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture","viewerModes":1,"singleWindow":1}"#,
      sibling: #"{"id":72,"title":"Sibling sample","appName":"Fixture","bundleID":"example.fixture","width":640,"height":480}"#)
  ]

  private enum V2Packets {
    static let requestId = "a1000000-0000-4000-8000-000000000001"
    static let pending = "a2000000-0000-4000-8000-000000000002"
    static let choice = "a4000000-0000-4000-8000-000000000004"
    static let otherChoice = "a5000000-0000-4000-8000-000000000005"
    static let unknownChoice = "a6000000-0000-4000-8000-000000000006"

    static let offer = #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"90000000-0000-4000-8000-000000000009","active":{"none":{}},"windows":[],"viewerModes":{"generation":"a1000000-0000-4000-8000-000000000001","offered":["mirror","windows"],"singleWindow":{"version":2,"phase":"offered"}}}"#
    static let waiting = #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"90000000-0000-4000-8000-000000000009","active":{"none":{}},"windows":[],"viewerModes":{"generation":"a2000000-0000-4000-8000-000000000002","offered":["windows"],"singleWindow":{"version":2,"phase":"pending","request":"a1000000-0000-4000-8000-000000000001","choices":[{"id":"a4000000-0000-4000-8000-000000000004","app":"Fixture","title":"Sample"},{"id":"a5000000-0000-4000-8000-000000000005","app":"Other","title":""}]}}}"#
    static let granted = #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"90000000-0000-4000-8000-000000000009","active":{"window":{"_0":71}},"windows":[{"id":71,"title":"Approved sample","appName":"Fixture","bundleID":"example.fixture","width":640,"height":480}],"viewerModes":{"generation":"a3000000-0000-4000-8000-000000000003","offered":["windows"],"singleWindow":{"version":2,"phase":"granted","request":"a1000000-0000-4000-8000-000000000001","windowId":71,"pictureScope":"a4000000-0000-4000-8000-000000000004","control":true},"active":"windows"}}"#
    static let requestPayload = #"{"mode":"windows","generation":"a1000000-0000-4000-8000-000000000001","singleWindow":2}"#
  }

  @MainActor
  private final class Viewer {
    let transport = RouteTransport()
    let ticket = MirrorModuleLifecycle.Admission()
    let focus = MirrorRouteFocus(macId: "Fixture")
    let ingress = MirrorIngressAdmission()
    let surface = MirrorRenderDriver()
    var now = ContinuousClock.now + .seconds(3600)
    let singleWindowVersion: Int
    lazy var session = MirrorSession(
      viewOnly: true, singleWindowVersion: singleWindowVersion, offerNow: { [unowned self] in self.now })
    var firstFrames = 0
    var successes = 0
    var clears = 0

    init(singleWindowVersion: Int = 1) {
      self.singleWindowVersion = singleWindowVersion
      session.transport = transport
      session.onFirstFrame = { [weak self] _, _, target in
        precondition(target == .window)
        self?.firstFrames += 1
      }
      session.onShare = { [weak self] state in
        if case .sharingWindow = state { self?.successes += 1 }
      }
      session.onShareEnded = { [weak self] in self?.clears += 1 }
      precondition(session.installPictureBinding { [ingress, surface] grant in
        if let grant {
          guard let binding = ingress.attach(tag: grant) else { return false }
          return surface.bind(tag: grant, nonce: binding.nonce)
        }
        guard let old = ingress.current() else { return true }
        return ingress.revoke(expectedTag: old.tag, expectedNonce: old.nonce)
          && surface.revoke(expectedTag: old.tag, expectedNonce: old.nonce)
      })
    }

    func open(_ offer: String) async throws -> RouteLink {
      let route = MirrorHomeSelection(revision: "fixture", current: { true },
        observe: { _ in {} }, removed: {})
      let token = try session.prepareRoute(macId: focus.macId, selection: route, admission: ticket)
      _ = try await session.connectRoute(macId: focus.macId, attempt: token, admission: ticket)
      let link = transport.links.last!
      link.list(#"{"macName":"Fixture Mac","active":{"none":{}},"windows":[],"scopedWindow":true,"launchID":"F0000000-0000-4000-8000-000000000007","pointerTilt":1,"scopedViewport":1}"#)
      precondition(session.ownerToken == token && session.sources == .init())
      link.list(offer)
      return link
    }

    func request(_ link: RouteLink) async -> Task<Void, Error> {
      let owner = session.ownerToken!
      let task = Task {
        try await session.shareMacWindow(expectedOwner: owner, focus: focus, isAppActive: { true })
      }
      await link.wrote.wait()
      return task
    }

    var blank: Bool {
      ingress.current() == nil && surface.activeGrant == nil && !surface.hasPending
        && session.lastFrame == nil && session.share == .none
    }

    func frame(_ link: RouteLink) -> MirrorRenderDriver.Commit {
      let grant = session.pictureGrant(owner: link.owner)!
      let binding = ingress.current()!
      precondition(ingress.shouldAdmit(traveling: grant))
      precondition(surface.offer(tag: grant, nonce: binding.nonce, sequence: 1,
        size: .init(width: 640, height: 480), image: NSObject()))
      return surface.takeCommit()!
    }
  }

  private static func approvedWindow() async throws {
    for packets in vectors {
      let hello = MirrorNegotiatedHello(appVersion: "0.7.0", build: "1", protocolVersion: 1, device: "Fixture")
      let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(hello)) as! NSDictionary
      let expected = try JSONSerialization.jsonObject(with: Data(packets.hello.utf8)) as! NSDictionary
      check(encoded == expected, "Hello negotiates only the two viewer capabilities")
      let a = Viewer(), b = Viewer()
      let link = try await a.open(packets.offer)
      let other = try await b.open(packets.offer)
      check(a.session.sources == .init(screenOffered: true, devicePicker: true)
        && link.writeCount == 0 && other.writeCount == 0, "Idle offer is not a request")
      let offer = try JSONDecoder().decode(MirrorWindowList.self, from: Data(packets.offer.utf8))
      let screen = mirrorViewerModeRequest(windowList: offer, displayId: nil, control: false)!
      let screenBody = try JSONSerialization.jsonObject(with: JSONEncoder().encode(screen)) as! NSDictionary
      check(screenBody == ["mode": "mirror", "generation": screen.generation, "control": false],
        "The shared offer keeps the original view-only screen request")
      let start = await a.request(link)
      let sent = try JSONSerialization.jsonObject(with: link.lastRequest!) as! NSDictionary
      let request = try JSONSerialization.jsonObject(with: Data(packets.request.utf8)) as! NSDictionary
      check(sent == request && link.writeCount == 1, "Only the consumed offer and window mode cross kind 216")
      link.list(packets.waiting)
      check(a.session.share == .starting(target: "window") && a.session.sources == .init()
        && a.session.pictureGrant(owner: link.owner) == nil && a.ingress.current() == nil,
        "Waiting authorizes no media, metadata or further selection")
      link.list(packets.approved)
      let frame = a.frame(link)
      check(frame.grant.windowId == 71 && a.session.share == .starting(target: "window")
        && a.firstFrames == 0 && a.successes == 0 && b.blank && other.writeCount == 0,
        "Only the requested viewer can accept a frame and no title is reported yet")
      var wrong = frame.grant
      wrong.windowId = 72
      var foreign = frame.grant
      foreign.owner += 1
      var stale = frame.grant
      stale.scope = "88888888-8888-4888-8888-888888888888"
      var unrelated = frame.grant
      unrelated.request = stale.scope
      for invalid in [wrong, foreign, stale, unrelated] {
        check(!a.ingress.shouldAdmit(traveling: invalid)
          && !a.session.surfaceAccepted(invalid, sequence: 1, size: frame.size),
          "The sibling, foreign owner, wrong request or wrong scope cannot acknowledge")
      }
      check(a.surface.checkCommit(frame), "The approved image is eligible for assignment")
      let ack = a.surface.confirmCommit(frame)!
      check(a.ingress.isCurrent(tag: ack.grant, nonce: ack.nonce)
        && a.session.surfaceAccepted(ack.grant, sequence: ack.sequence, size: ack.size),
        "The exact confirmed assignment acknowledges the grant")
      try await start.value
      check(a.session.share == .sharingWindow(app: "Fixture", title: "Approved sample", picture: ack.size)
        && a.firstFrames == 1 && a.successes == 1 && b.blank, "Only 71 is reported after confirmation")
      link.list(packets.freshOffer)
      check(a.blank && a.clears == 1 && a.session.ownerToken == nil && b.blank
        && !a.session.surfaceAccepted(ack.grant, sequence: 2, size: ack.size),
        "Publication withdrawal clears A and cannot substitute the sibling")
      await link.closing.wait()
      await b.session.disconnectRoute(b.session.ownerToken!)
    }
  }

  /// One v2 success: negotiate 2, publish the frozen choices, choose once,
  /// then accept the grant's picture and input only after it is drawn.
  private static func v2Window() async throws {
    let viewer = Viewer(singleWindowVersion: 2)
    viewer.session.registerControlFocus(viewer.focus)
    viewer.session.viewCallbackOwner = UUID()
    viewer.session.canPresentControl = { true }
    check(viewer.session.installAdmissionSource { 1 }, "The ingress fence is installed")
    let link = try await viewer.open(V2Packets.offer)
    let owner = viewer.session.ownerToken!
    let start = await viewer.request(link)
    let sent = try JSONSerialization.jsonObject(with: link.lastRequest!) as! NSDictionary
    let expected = try JSONSerialization.jsonObject(with: Data(V2Packets.requestPayload.utf8)) as! NSDictionary
    check(sent == expected && link.writeCount == 1, "A v2 offer asks for singleWindow 2")

    link.list(V2Packets.waiting)
    check(
      viewer.session.sources.windowOffer == MirrorSession.WindowOffer(
        offerId: V2Packets.requestId,
        choices: [
          MirrorSession.WindowOffer.Choice(id: V2Packets.choice, app: "Fixture", title: "Sample"),
          MirrorSession.WindowOffer.Choice(id: V2Packets.otherChoice, app: "Other", title: "Other"),
        ]) && !viewer.session.sources.devicePicker,
      "The pending choices publish exactly, with a title fallback")

    try await viewer.session.shareWindow(
      offerId: V2Packets.requestId, choiceId: V2Packets.choice, expectedOwner: owner,
      focus: viewer.focus)
    let choice = try JSONSerialization.jsonObject(with: link.lastChoice!) as! NSDictionary
    check(
      choice == ["action": "choose", "offer": V2Packets.requestId, "id": V2Packets.choice]
        && link.choiceCount == 1,
      "One opaque choice crosses kind 202")

    link.list(V2Packets.granted)
    check(viewer.session.sources.windowOffer == nil, "The grant withdraws the pending choices")
    viewer.session.canPresentControl = { false }
    viewer.session.controlViewDetached(viewer.session.viewCallbackOwner, layoutCheck: true)
    check(viewer.session.ownerToken == owner && !viewer.session.controlInputArmed,
      "Pre-frame layout waits for pixels without arming or disconnecting")
    viewer.session.canPresentControl = { true }
    let frame = viewer.frame(link)
    check(frame.grant.windowId == 71 && frame.grant.scope == V2Packets.choice,
      "The chosen id is the picture and input scope")
    check(viewer.surface.checkCommit(frame), "The granted image is eligible")
    let ack = viewer.surface.confirmCommit(frame)!
    check(viewer.session.surfaceAccepted(ack.grant, sequence: ack.sequence, size: ack.size),
      "The drawn frame acknowledges the grant")
    check(viewer.session.sources.controlState == "active" && viewer.session.controlInputArmed,
      "Input is active only after the picture is displayed under the exact grant")
    try await start.value
    check(
      viewer.session.share == .sharingWindow(
        app: "Fixture", title: "Approved sample", picture: ack.size),
      "The original macWindow operation finishes on the exact picture")
    let closed = RouteSignal()
    viewer.session.onConnection = {
      if case .closed = $0 { closed.fire() }
    }
    let notice = MirrorGoodbye(message: nil, mayReconnect: true, windowClosed: true)
    link.goodbye?(notice)
    await closed.wait()
    check(viewer.session.share == .ended(reason: "windowClosed", endedOwner: owner)
      && viewer.session.lastFrame == nil, "The ended window belongs to the retired link")
    _ = try await viewer.open(V2Packets.offer)
    let replacement = viewer.session.ownerToken!
    link.goodbye?(notice)
    check(viewer.session.ownerToken == replacement && viewer.session.share == .none,
      "A late goodbye cannot retire the fresh picker")
    await viewer.session.disconnectRoute(replacement)
  }

  /// One v2 rejection: an ownerless, unknown or mismatched choice is refused
  /// before anything reaches the dedicated transport.
  private static func v2WindowRefusal() async throws {
    do {
      let viewer = Viewer(singleWindowVersion: 2)
      let link = try await viewer.open(V2Packets.offer)
      let owner = viewer.session.ownerToken!
      let start = await viewer.request(link)
      let refusal = #"{"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"90000000-0000-4000-8000-000000000009","active":{"none":{}},"windows":[],"viewerModes":{"generation":"\#(V2Packets.pending)","offered":["windows"],"note":"permission:screenRecording","singleWindow":{"version":2,"phase":"pending","request":"\#(V2Packets.requestId)","choices":[]}}}"#
      link.list(refusal)
      check(viewer.session.share == .none && viewer.session.sources.deniedPermission == "screenRecording",
        "Recording refusal ends loading without retiring the route")
      if case .success = await start.result { preconditionFailure("A refusal cannot start a picture") }
      link.list(refusal)
      check(viewer.session.ownerToken == owner && viewer.session.sources.windowOffer == nil,
        "Repeating a refusal cannot reopen choices")
      await viewer.session.disconnectRoute(owner)
      check(viewer.session.sources.deniedPermission == nil, "The refusal belongs to the retired Mac")
    }

    let viewer = Viewer(singleWindowVersion: 2)
    let link = try await viewer.open(V2Packets.offer)
    let owner = viewer.session.ownerToken!
    let pending = await viewer.request(link)
    link.list(V2Packets.waiting)

    func refuses(_ label: String, _ work: () async throws -> Void) async {
      do {
        try await work()
        preconditionFailure(label)
      } catch let failure as MirrorModuleError {
        check(failure.code == "notOffered", label)
      } catch {
        preconditionFailure(label)
      }
    }
    let old = Viewer(singleWindowVersion: 2)
    let oldLink = try await old.open(vectors[0].offer)
    let oldOwner = old.session.ownerToken!
    await refuses("A v2 client cannot request a Mac-side chooser") {
      try await old.session.shareMacWindow(
        expectedOwner: oldOwner, focus: old.focus, isAppActive: { true })
    }
    check(!old.session.sources.devicePicker && oldLink.writeCount == 0, "A v1 offer stays hidden")
    await old.session.disconnectRoute(oldOwner)
    await refuses("An ownerless choice is refused") {
      try await viewer.session.shareWindow(
        offerId: V2Packets.requestId, choiceId: V2Packets.choice)
    }
    await refuses("An id outside the frozen choices is refused") {
      try await viewer.session.shareWindow(
        offerId: V2Packets.requestId, choiceId: V2Packets.unknownChoice,
        expectedOwner: owner, focus: viewer.focus)
    }
    await refuses("A different offer is refused") {
      try await viewer.session.shareWindow(
        offerId: V2Packets.unknownChoice, choiceId: V2Packets.choice,
        expectedOwner: owner, focus: viewer.focus)
    }
    check(link.choiceCount == 0 && link.writeCount == 1, "Refused choices send nothing")
    await viewer.session.disconnectRoute(owner)
    if case .success = await pending.result {
      preconditionFailure("A refused choice left the window share running")
    }
  }

  private static func deniedWindow() async throws {
    for packets in vectors {
      let a = Viewer()
      let old = try await a.open(packets.offer)
      let owner = a.session.ownerToken!
      let start = await a.request(old)
      old.list(packets.waiting)
      old.list(packets.approved)
      let frame = a.frame(old)
      await a.session.releaseRoute(owner)
      if case .success = await start.result { preconditionFailure("Exit resolved a pending start") }
      let replacement = try await a.open(packets.freshOffer)
      old.list(packets.approved)
      await a.session.stopSharingRoute(owner)
      check(a.blank && a.session.sources.devicePicker && replacement.writeCount == 0
        && !a.ingress.shouldAdmit(traveling: frame.grant)
        && !a.surface.offer(tag: frame.grant, nonce: frame.nonce, sequence: 2, size: frame.size, image: NSObject())
        && !a.surface.checkCommit(frame) && a.surface.confirmCommit(frame) == nil
        && !a.session.surfaceAccepted(frame.grant, sequence: frame.sequence, size: frame.size)
        && a.firstFrames == 0 && a.successes == 0, "Old list, pixel and ACK cannot revive a retired attempt")
      do {
        try await a.session.shareMacWindow(expectedOwner: owner, focus: a.focus, isAppActive: { true })
        preconditionFailure("A stale owner requested a new window")
      } catch let error as MirrorModuleError {
        check(error.code == "superseded" && replacement.writeCount == 0, "Owner is scoped to one attempt")
      }
      replacement.list(packets.approved)
      check(a.session.ownerToken == nil && a.blank, "A fresh socket cannot inherit a publication")
      await replacement.closing.wait()

      for reason in ["denied", "cancel", "skipWaiting", "blur", "timeout", "replacement", "sibling",
                     "malformed", "wrongRequest"] {
        let viewer = Viewer()
        let link = try await viewer.open(packets.offer)
        let pending = await viewer.request(link)
        if reason != "skipWaiting" { link.list(packets.waiting) }
        switch reason {
        case "denied": link.list(packets.freshOffer)
        case "cancel": await viewer.session.stopSharingRoute(viewer.session.ownerToken!)
        case "skipWaiting": link.list(packets.approved)
        case "malformed":
          link.list(packets.approved.replacingOccurrences(of: #""_0":71"#, with: #""_0":72"#))
        case "wrongRequest":
          let decoded = try JSONDecoder().decode(MirrorWindowList.self, from: Data(packets.approved.utf8))
          link.list(packets.approved.replacingOccurrences(of: decoded.viewerModes!.singleWindow!.request!,
            with: "88888888-8888-4888-8888-888888888888"))
        case "blur":
          link.list(packets.approved)
          let inflight = viewer.frame(link)
          viewer.focus.retire()
          check(!viewer.session.surfaceAccepted(inflight.grant, sequence: 1, size: inflight.size),
            "Synchronous blur fences an ACK ahead of actor cleanup")
          viewer.session.retireRouteFocus(viewer.focus)
        case "timeout":
          viewer.now += .seconds(64)
          link.list(packets.waiting)
          link.list(packets.approved)
          let inflight = viewer.frame(link)
          viewer.now += .seconds(1)
          check(!viewer.session.surfaceAccepted(inflight.grant, sequence: 1, size: inflight.size),
            "Repeated pending publication cannot extend the original start deadline")
          link.list(packets.approved)
        case "replacement":
          link.list(packets.approved)
          let scope = viewer.session.pictureGrant(owner: link.owner)!.scope
          link.list(packets.approved.replacingOccurrences(of: scope, with: "88888888-8888-4888-8888-888888888888"))
        default:
          link.list(packets.approved)
          link.list(packets.approved.replacingOccurrences(of: ":71", with: ":72"))
        }
        if case .success = await pending.result { preconditionFailure("Unexpected success for \(reason)") }
        check(viewer.blank && viewer.session.ownerToken == nil && viewer.successes == 0,
          "Denial clears all authority for \(reason)")
        await link.closing.wait()
      }

      let approved = packets.approved
      let list = try JSONDecoder().decode(MirrorWindowList.self, from: Data(approved.utf8))
      let modes = list.viewerModes!, single = modes.singleWindow!
      var invalid = [
        approved.replacingOccurrences(of: #""_0":71"#, with: #""_0":72"#),
        approved.replacingOccurrences(of: #""windowId":71"#, with: #""windowId":0"#),
        approved.replacingOccurrences(of: #""windowId":71"#, with: #""windowId":4294967296"#),
        approved.replacingOccurrences(of: #""version":1"#, with: #""version":true"#),
        approved.replacingOccurrences(of: #""windows":["#, with: #""windows":["# + packets.sibling + ","),
        approved.replacingOccurrences(of: single.pictureScope!, with: single.request!),
        approved.replacingOccurrences(of: single.pictureScope!, with: modes.generation),
        approved.replacingOccurrences(of: #""phase":"granted""#, with: #""phase":"granted","control":false"#),
        approved.replacingOccurrences(of: #""active":"windows""#, with: #""active":"windows","mirror":null"#)
      ]
      for uuid in [list.launchID!, modes.generation, single.request!, single.pictureScope!] where uuid != uuid.uppercased() {
        invalid.append(approved.replacingOccurrences(of: uuid, with: uuid.uppercased()))
      }
      for key in ["pointerTilt", "scopedViewport", "scopedWindowSwitch", "clipboard", "scopedAudio",
                  "terminalInput", "uploadGrant", "siblingWindowPreviews", "locked", "offConsole"] {
        invalid.append("{\"\(key)\":true," + approved.dropFirst())
      }
      for malformed in invalid {
        check((try? JSONDecoder().decode(MirrorWindowList.self, from: Data(malformed.utf8))) == nil,
          "Malformed or over-permissioned publication cannot become a catalog")
      }
    }
  }

  private static func run(
    _ label: String, _ body: @MainActor () async throws -> Void
  ) async throws {
    let watchdog = Task.detached {
      do { try await Task.sleep(for: .seconds(12)) } catch { return }
      FileHandle.standardError.write(Data("Route owner probe timed out in \(label)\n".utf8))
      exit(2)
    }
    defer { watchdog.cancel() }
    try await body()
  }

  private static func lockedCatalogRetiresHomeRoute() async throws {
    let transport = RouteTransport()
    let session = MirrorSession(viewOnly: true)
    session.transport = transport
    let selected = MirrorHomeSelection(
      revision: "fixture", current: { true }, observe: { _ in {} }, removed: {})
    let first = try session.prepareRoute(macId: "A", selection: selected)
    _ = try await session.connectRoute(macId: "A", attempt: first)
    let firstLink = transport.links[0]
    firstLink.offerScreen()
    check(session.sources.screenOffered, "Fresh Home catalog offers Mirror")

    let locked = RouteSignal()
    session.onConnection = {
      if $0 == .closed(macId: "A", reason: "macLocked", message: nil, willRetry: false) {
        locked.fire()
      }
    }
    firstLink.list(#"{"macName":"Fixture","windows":[],"locked":true}"#)
    await locked.wait()
    check(session.ownerToken == nil && session.lastFrame == nil && !session.sources.screenOffered,
      "Lock retires the entire route, not just its offer")
    firstLink.offerScreen()
    check(!session.sources.screenOffered, "An old offer cannot open the retired route")

    let second = try session.prepareRoute(macId: "A", selection: selected)
    _ = try await session.connectRoute(macId: "A", attempt: second)
    let secondLink = transport.links[1]
    firstLink.list(#"{"macName":"Fixture","windows":[],"locked":true}"#)
    secondLink.offerScreen()
    check(session.ownerToken == second && session.sources.screenOffered,
      "Only the fresh attempt may see a fresh offer")

    let unavailable = RouteSignal()
    session.onConnection = {
      if $0 == .closed(macId: "A", reason: "macSessionUnavailable", message: nil, willRetry: false) {
        unavailable.fire()
      }
    }
    secondLink.list(#"{"macName":"Fixture","windows":[],"locked":true,"offConsole":true}"#)
    await unavailable.wait()
    check(session.ownerToken == nil && !session.sources.screenOffered,
      "Off-console takes precedence over the lock bit and closes without retry")
  }

  /// A waiting viewer keeps its link and names the Mac's own lock state.
  private static func waitingLockPath() async throws {
    let session = MirrorSession()
    let transport = RouteTransport()
    session.transport = transport
    let attempt = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: attempt)
    let link = transport.links.last!
    link.list(#"{"macName":"Fixture","windows":[]}"#)
    link.list(#"{"macName":"Fixture","windows":[],"locked":true}"#)
    check(session.sources.unavailable == "macLocked", "A waiting viewer names the Mac's lock")
    check(session.connection != .closed(macId: "A", reason: "macLocked", message: nil, willRetry: false),
      "A waiting viewer is not closed by a locked catalog")
    link.list(#"{"macName":"Fixture","windows":[],"locked":true,"offConsole":true}"#)
    check(session.sources.unavailable == "otherUserOnScreen", "Off-console takes precedence over the lock bit")
    link.list(#"{"macName":"Fixture","windows":[]}"#)
    check(session.sources.unavailable == nil, "An unlocked catalog withdraws the lock")
    await session.disconnect()
  }

  /// The Mac's goodbye reason reaches the phone's close reason.
  private static func hostGoodbyePath() async throws {
    let cases: [(String, String)] = [
      ("pairingRequired", "pairingRequired"), ("quit", "macQuit"), ("busy", "busy"),
      ("update", "updateRequired"), ("removed", "removed"), ("remoteOff", "refused"),
      ("internetOff", "refused"), ("future", "networkLost"),
    ]
    for (reason, expected) in cases {
      let session = MirrorSession()
      let transport = RouteTransport()
      session.transport = transport
      let attempt = try session.prepareRoute(macId: "A")
      _ = try await session.connectRoute(macId: "A", attempt: attempt)
      let link = transport.links.last!
      let closed = RouteSignal()
      session.onConnection = { state in
        if case .closed("A", let got, _, false) = state {
          check(got == expected, "\(reason) closes as \(expected), got \(got)")
          closed.fire()
        }
      }
      link.goodbye?(MirrorGoodbye(message: nil, mayReconnect: false, hostReason: reason))
      await closed.wait()
      check(session.ownerToken == nil, "A named goodbye retires the owner")
    }
  }

  /// A retry window that cannot start still names the Mac's reason.
  private static func retryHostReasonPath() async throws {
    let session = MirrorSession()
    let transport = RouteTransport()
    session.transport = transport
    session.reconnect = MirrorReconnectPolicy(maxAttempts: 0)
    let attempt = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: attempt)
    let link = transport.links.last!
    let closed = RouteSignal()
    session.onConnection = { state in
      if case .closed("A", let got, _, false) = state {
        check(got == "macSleeping", "A refused retry after sleep still says the Mac slept, got \(got)")
        closed.fire()
      }
    }
    link.goodbye?(MirrorGoodbye(
      message: "The Mac went to sleep.", mayReconnect: true, hostReason: "sleep"))
    await closed.wait()
  }

  static func main() async throws {
    HomeRouteGate.shared.setInstalled(true)
    defer { HomeRouteGate.shared.setInstalled(false) }
    try await run("authenticated Home lock and off-console", lockedCatalogRetiresHomeRoute)
    try await run("waiting lock", waitingLockPath)
    try await run("host goodbye reasons", hostGoodbyePath)
    try await run("retry keeps the host reason", retryHostReasonPath)
    try await run("one confirmed window", approvedWindow)
    try await run("v2 window", v2Window)
    try await run("v2 window refusal", v2WindowRefusal)
    try await run("retired window", deniedWindow)
    try await run("replacement during held close", mainPath)
    try await run("release and refusal", failurePath)
    try await run("current Home refusal", homeFailurePath)
    print("ROUTE OWNER PROBE: \(assertions) assertions passed in main and failure cases")
  }
}
