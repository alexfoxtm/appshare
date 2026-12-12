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
  let owner: Int
  let receive: (MirrorInbound) -> Void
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
        writeCount += 1
        wrote.fire()
      }
    }) else { throw MirrorLiveTransportError.unauthorized }
  }

  func offerScreen() {
    list(#"{"macName":"Fixture","windows":[],"viewerModes":{"generation":"11111111-1111-4111-8111-111111111111","offered":["mirror"]}}"#)
  }

  func grantScreen() {
    list(#"{"macName":"Fixture","windows":[],"viewerModes":{"generation":"22222222-2222-4222-8222-222222222222","offered":["mirror"],"active":"mirror","mirror":{"displays":[{"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","name":"Fixture"}],"display":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","canControl":false,"pictureScope":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}}}"#)
  }

  private func list(_ json: String) {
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
    let blurred = MirrorRouteFocus(macId: "A")
    let holdWrite = RouteSignal()
    newLink.holdWrite = holdWrite
    let delayedShare = Task {
      try await session.shareScreen(displayId: nil, expectedOwner: replacement, focus: blurred)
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
        try await session.shareScreen(displayId: nil, expectedOwner: replacement, focus: focus)
        preconditionFailure("A retired focus or foreign peer was admitted")
      } catch let failure as MirrorModuleError {
        check(failure.code == code, "Admission rejects the retired focus and the wrong peer")
      }
    }

    let share = Task {
      try await session.shareScreen(displayId: nil, expectedOwner: replacement, focus: refocused)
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
      try await session.shareScreen(displayId: nil, expectedOwner: replacement, focus: finalFocus)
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

  static func main() async throws {
    try await run("replacement during held close", mainPath)
    try await run("release and refusal", failurePath)
    try await run("current Home refusal", homeFailurePath)
    print("ROUTE OWNER PROBE: \(assertions) assertions passed in main and failure cases")
  }
}
