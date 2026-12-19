import CoreGraphics
import Foundation
import ImageIO
import os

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

  /// Whether it already fired, without waiting.
  var hasFired: Bool { ready }
}

/// Deterministic stand-in for MirrorSession's retry and stable timers. Each
/// timer keeps its own slot so a test can prove that a drop cancels the stable
/// window instead of letting it fire inside the next attempt.
@MainActor
private final class ManualRetryScheduler {
  private struct Timer {
    let generation: Int
    let delay: Duration
    let fire: @MainActor () -> Void
  }

  private var timers: [Timer] = []
  private var generation = 0
  private(set) var delays: [Duration] = []

  func schedule(_ delay: Duration, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
    delays.append(delay)
    generation += 1
    let mine = generation
    timers.append(Timer(generation: mine, delay: delay, fire: fire))
    return { [weak self] in
      self?.timers.removeAll { $0.generation == mine }
    }
  }

  var isPending: Bool { !timers.isEmpty }
  var pendingDelays: [Duration] { timers.map(\.delay) }

  /// Fires the oldest pending timer, the one real time would reach first.
  func fire() {
    guard !timers.isEmpty else { return }
    timers.removeFirst().fire()
  }
}

/// A hand-moved clock for the fast-retry floor.
private final class ManualClock {
  var now = ContinuousClock.now

  func advance(by duration: Duration) {
    now = now.advanced(by: duration)
  }
}

@MainActor
private final class FakeLink: MirrorLink {
  let owner: Int
  let receive: (MirrorInbound) -> Void
  let onClose: @MainActor (MirrorGoodbye) -> Void
  let attempted = Signal()
  let closing = Signal()
  let closeFinished = Signal()
  var heldWriteEntered = Signal()
  var writeFinished = Signal()
  var holdWrites: Signal?
  var holdClose: Signal?
  var attempts: [MirrorWireKind] = []
  var writes: [(MirrorWireKind, Data?)] = []
  var didWrite: ((MirrorWireKind) -> Void)?
  var closeStarts = 0
  var closes = 0

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void, onClose: @escaping @MainActor (MirrorGoodbye) -> Void) {
    self.owner = owner
    self.receive = receive
    self.onClose = onClose
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    attempts.append(kind)
    attempted.fire()
    if let holdWrites {
      heldWriteEntered.fire()
      await holdWrites.wait()
      writeFinished.fire()
    }
    let ok = commit({
      writes.append((kind, payload))
      didWrite?(kind)
    })
    guard ok else { throw MirrorLiveTransportError.unauthorized }
  }

  func close() async {
    closeStarts += 1
    closing.fire()
    await holdClose?.wait()
    // Close is cleanup: it must finish even when the attempt task that
    // received this late link was already cancelled.
    closes += 1
    closeFinished.fire()
  }

  func list(_ json: String, owner: Int? = nil) {
    receive(MirrorInbound(owner: owner ?? self.owner, kind: .windowList, payload: Data(json.utf8)))
  }

  func goodbye(
    mayReconnect: Bool = false, transportLost: Bool = false, message: String? = nil,
    hostReason: String? = nil
  ) {
    onClose(
      MirrorGoodbye(
        message: message, mayReconnect: mayReconnect, transportLost: transportLost,
        hostReason: hostReason))
  }
}

@MainActor
private final class FakeTransport: MirrorTransport {
  var links: [FakeLink] = []
  var opening: Signal?
  var holdOpen: Signal?
  /// Open calls made, including failed ones.
  var openCount = 0
  /// How many of the next opens throw instead of returning a link.
  var failNext = 0
  /// Each open's snapshot of the earlier links' completed closes, in order.
  var closesAtOpen: [[Int]] = []

  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    openCount += 1
    closesAtOpen.append(links.map(\.closes))
    if failNext > 0 {
      failNext -= 1
      throw MirrorModuleError.connectionFailed
    }
    let link = FakeLink(owner: owner, receive: onMessage, onClose: onClose)
    links.append(link)
    opening?.fire()
    await holdOpen?.wait()
    return link
  }
}

private let displayA = "22222222-2222-4222-8222-222222222222"
private let displayB = "33333333-3333-4333-8333-333333333333"
private let picture = "55555555-5555-4555-8555-555555555555"
private let secondPicture = "66666666-6666-4666-8666-666666666666"
private let spacesRevision = "77777777-7777-4777-8777-777777777777"
private let controlScope = "44444444-4444-4444-8444-444444444444"
private let legacyList = #"{"macName":"Fixture","windows":[]}"#
private let size = MirrorGeometry.Size(width: 1440, height: 900)

private func offer(
  _ revision: Int, active: Bool = true, note: Bool = false, control: Bool = false,
  display: String = displayA, scopeID: String = picture, consent: String? = nil,
  scope: String = controlScope, inputPaused: Bool = false, spaces: Bool = false,
  hold: String? = nil
) -> String {
  let controlScopeField = control ? #""controlScope":"\#(scope)","# : ""
  let phase = control ? "granted" : consent
  let request = phase == "offered" ? "" : #","request":"11111111-1111-4111-8111-111111111112""#
  let approval = phase.map { #""controlConsent":{"version":1,"phase":"\#($0)"\#(request)},"# } ?? ""
  let holdField = hold.map { #""controlHold":"\#($0)","# } ?? ""
  let paused = inputPaused ? #""inputPaused":true,"# : ""
  let spacesOffer = spaces
    ? #""spaces":{"revision":"\#(spacesRevision)","current":"2","ids":["1","2","3"],"consentSwitch":1},"#
    : ""
  let grant = """
    "active":"mirror",
    "mirror":{"displays":[{"id":"\(displayA)","name":"Built-in"},{"id":"\(displayB)","name":"External"}],
      "display":"\(display)","canControl":true,\(controlScopeField)\(approval)\(holdField)\(paused)\(spacesOffer)"pictureScope":"\(scopeID)"},
    """
  return """
    {"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"desktop":{}},"viewerModes":{
      \(active ? grant : "")\(note ? "\"note\":\"Rejected\"," : "")
      "generation":"11111111-1111-4111-8111-11111111111\(revision)","offered":["mirror","windows"]}}
    """
}

@main
@MainActor
struct MirrorOwnedLinkProbe {
  static var assertions = 0
  private static let auto = MirrorStreamPreferences(maxFrameRate: 0, maxStreamLongEdge: 0)!

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func connected() async throws -> (MirrorSession, FakeTransport, FakeLink) {
    let transport = FakeTransport()
    let session = MirrorSession()
    session.transport = transport
    _ = try await session.connect(macId: "A", macName: "A")
    return (session, transport, transport.links[0])
  }

  private static func makeReconnecting(
    clock: ManualClock? = nil
  ) -> (MirrorSession, FakeTransport, ManualRetryScheduler) {
    let transport = FakeTransport()
    let scheduler = ManualRetryScheduler()
    let session = MirrorSession(
      now: { clock?.now ?? .now },
      retrySchedule: { delay, fire in scheduler.schedule(delay, fire) })
    session.transport = transport
    var policy = MirrorReconnectPolicy()
    policy.delay = { _ in .seconds(1) }
    session.reconnect = policy
    return (session, transport, scheduler)
  }

  private static func reconnecting(
    clock: ManualClock? = nil
  ) async throws -> (MirrorSession, FakeTransport, ManualRetryScheduler) {
    let made = makeReconnecting(clock: clock)
    _ = try await made.0.connect(macId: "A", macName: "A")
    return made
  }

  /// A connected route session over the fake transport, with an injectable preflight.
  private static func routed(
    canReconnect: @escaping @Sendable () -> Bool
  ) async throws -> (MirrorSession, FakeTransport, ManualRetryScheduler, MirrorHomeSelection) {
    let (session, transport, scheduler) = makeReconnecting()
    let selection = MirrorHomeSelection(
      revision: "revision", current: { true }, observe: { _ in {} }, removed: {},
      canReconnect: canReconnect)
    let token = try session.prepareRoute(macId: "A", selection: selection)
    _ = try await session.connectRoute(macId: "A", attempt: token, macName: "Studio")
    check(
      session.connection == .connected(macId: "A", macName: "Studio"),
      "the route's connected state keeps the saved Mac name")
    return (session, transport, scheduler, selection)
  }

  private static func waitFor(
    _ session: MirrorSession, _ match: @escaping @MainActor (MirrorSession.Connection) -> Bool
  ) async {
    if match(session.connection) { return }
    let signal = Signal()
    let previous = session.onConnection
    session.onConnection = { connection in
      previous?(connection)
      if match(connection) { signal.fire() }
    }
    await signal.wait()
    session.onConnection = previous
  }

  private static func isConnected(_ connection: MirrorSession.Connection) -> Bool {
    if case .connected = connection { return true }
    return false
  }

  private static func isClosed(_ connection: MirrorSession.Connection) -> Bool {
    if case .closed = connection { return true }
    return false
  }

  /// A close publishes its closed state from an unstructured task after the
  /// link finishes closing. Yields let that task run; the bound keeps a
  /// missing close a failure instead of a hang.
  private static func drainClose(_ session: MirrorSession, turns: Int = 100) async {
    for _ in 0..<turns where !isClosed(session.connection) {
      await Task.yield()
    }
  }

  private static func retryRows() async throws {
    // S9: a host-authorized goodbye starts exactly one retry.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S9 publishes attempt 1")
      check(transport.openCount == 1 && scheduler.isPending, "S9 waits for the backoff")
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.openCount == 2, "S9 one open per attempt")
      check(session.connection == .connected(macId: "A", macName: "A"), "S9 retry succeeds")
    }

    // S1: the old link closed before the replacement opened, and inherited no writes.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.closesAtOpen.count == 2 && transport.closesAtOpen[1] == [1],
        "S1 old link closed before the next open")
      check(transport.links[1].writes.isEmpty && transport.links[1].attempts.isEmpty,
        "S1 replacement inherits nothing")
    }

    // S2: a failed attempt moves to attempt 2, and the second succeeds.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.failNext = 1
      transport.links[0].goodbye(mayReconnect: true)
      scheduler.fire()
      await waitFor(session) { $0 == .reconnecting(macId: "A", attempt: 2) }
      check(scheduler.isPending, "S2 second backoff armed")
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.openCount == 3, "S2 three opens")
    }

    // S3: the cap ends in one terminal Closed, with no timer left.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.failNext = 100
      transport.links[0].goodbye(mayReconnect: true)
      for attempt in 1...5 {
        check(session.connection == .reconnecting(macId: "A", attempt: attempt), "S3 attempt \(attempt)")
        scheduler.fire()
        if attempt < 5 {
          await waitFor(session) { $0 == .reconnecting(macId: "A", attempt: attempt + 1) }
        }
      }
      await waitFor(session, isClosed)
      check(!scheduler.isPending, "S3 no timer survives")
      check(transport.openCount == 6, "S3 initial plus five retries")
      check(Self.isClosed(session.connection), "S3 terminal")
    }

    // S8: the host said final, so nothing retries.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: false)
      await waitFor(session, isClosed)
      check(!scheduler.isPending && transport.openCount == 1, "S8 no retry")
    }

    // S10: a drop inside the stable window keeps the budget; a stable window resets it.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      scheduler.fire()
      await waitFor(session, isConnected)
      check(scheduler.pendingDelays.contains(.seconds(30)), "S10 inside the stable window")
      transport.links[1].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 2),
        "S10 an early drop continues the sequence")
      check(!scheduler.pendingDelays.contains(.seconds(30)), "S10 a drop cancels the stable timer")
      scheduler.fire()
      await waitFor(session, isConnected)
      scheduler.fire()
      check(!scheduler.isPending, "S10 the stable window is consumed")
      transport.links[2].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1),
        "S10 a stable link restarts at 1")
    }

    // A terminal close inside the stable window leaves no timer behind.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      scheduler.fire()
      await waitFor(session, isConnected)
      check(scheduler.isPending, "Stable timer armed after the retry")
      await session.disconnect()
      check(!scheduler.isPending, "Terminal close cancels the stable timer")
      check(isClosed(session.connection), "Terminal close published")
    }

    // S1': a lost transport (no host goodbye) retries only when the route admits it.
    do {
      let (session, transport, scheduler, _) = try await routed(canReconnect: { true })
      transport.links[0].goodbye(transportLost: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S1' transport loss retries")
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.openCount == 2, "S1' one retry open")
      check(transport.closesAtOpen.count == 2 && transport.closesAtOpen[1] == [1],
        "S1' old link closed before the next open")
      check(transport.links[1].writes.isEmpty && transport.links[1].attempts.isEmpty,
        "S1' replacement inherits nothing")
    }

    // A lost transport with a refused preflight goes straight to Offline.
    do {
      let (session, transport, scheduler, _) = try await routed(canReconnect: { false })
      transport.links[0].goodbye(transportLost: true)
      check(!scheduler.isPending, "No backoff without the preflight")
      await waitFor(session, isClosed)
      if case let .closed(_, reason, _) = session.connection { check(reason == "networkLost", "No preflight: Offline") }
      else { check(false, "No preflight: terminal") }
      check(transport.openCount == 1, "No preflight: zero retry opens")
    }

    // S7: a metered overlay is refused before any Reconnecting.
    do {
      let (session, transport, scheduler, _) = try await routed(canReconnect: { true })
      session.reconnect.overlayCost = { .metered }
      transport.links[0].goodbye(transportLost: true)
      check(!scheduler.isPending, "S7 no backoff")
      await waitFor(session, isClosed)
      if case let .closed(_, reason, message) = session.connection {
        check(reason == "refused", "S7 refused")
        check(message == "Reconnecting would use a metered network.", "S7 safe message")
      } else { check(false, "S7 terminal") }
      check(transport.openCount == 1, "S7 zero retry opens")
    }

    // S4: Stop in the backoff cancels the timer.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S4 reconnecting")
      await session.disconnect()
      check(!scheduler.isPending, "S4 timer cancelled")
      scheduler.fire()
      check(transport.openCount == 1, "S4 no attempt after Stop")
      if case let .closed(_, reason, _) = session.connection { check(reason == "userDisconnected", "S4 stop reason") }
      else { check(false, "S4 terminal") }
    }

    // S4': the owner-scoped route Stop in the backoff also cancels: the retry
    // retirement cleared the share refs, so the old share guards would no-op.
    do {
      let (session, transport, scheduler, _) = try await routed(canReconnect: { true })
      let token = session.ownerToken!
      transport.links[0].goodbye(transportLost: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S4' reconnecting")
      await session.stopSharingRoute(token)
      check(!scheduler.isPending, "S4' timer cancelled")
      scheduler.fire()
      check(transport.openCount == 1, "S4' no attempt after Stop")
      if case let .closed(_, reason, _) = session.connection { check(reason == "userDisconnected", "S4' stop reason") }
      else { check(false, "S4' terminal") }
    }

    // S5: Stop while the first attempt is held open still owns the late link.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      let opening = Signal()
      let hold = Signal()
      transport.opening = opening
      transport.holdOpen = hold
      scheduler.fire()
      await opening.wait()
      check(transport.openCount == 2, "S5 attempt in flight")
      let late = transport.links[1]
      await session.disconnect()
      hold.fire()
      await late.closeFinished.wait()
      check(late.closes == 1, "S5 late link closed once")
      check(transport.openCount == 2, "S5 no attempt 2")
      if case let .closed(_, reason, _) = session.connection { check(reason == "userDisconnected", "S5 stop reason") }
      else { check(false, "S5 terminal") }
    }

    // S6: a replaced target ends the retry before it dials.
    do {
      let canReconnect = OSAllocatedUnfairLock(initialState: true)
      let (session, transport, scheduler, _) = try await routed(canReconnect: { canReconnect.withLock { $0 } })
      transport.links[0].goodbye(transportLost: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S6 reconnecting")
      canReconnect.withLock { $0 = false }
      scheduler.fire()
      await waitFor(session, isClosed)
      check(transport.openCount == 1, "S6 no dial")
      if case let .closed(_, reason, _) = session.connection { check(reason == "refused", "S6 replaced target") }
      else { check(false, "S6 terminal") }
    }

    // S11: an admission that ends during the backoff is caught at the fire.
    do {
      let lifecycle = MirrorModuleLifecycle()
      let module = UUID()
      lifecycle.activate(module)
      let admission = try lifecycle.admission(for: module).get()
      let (session, transport, scheduler) = makeReconnecting()
      _ = try await session.connect(macId: "A", macName: "A", admission: admission)
      transport.links[0].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S11 reconnecting")
      lifecycle.enterBackground(module)
      scheduler.fire()
      await waitFor(session, isClosed)
      check(transport.openCount == 1, "S11 no dial after sign-out")
      if case let .closed(_, reason, _) = session.connection { check(reason == "userDisconnected", "S11 signed out") }
      else { check(false, "S11 terminal") }
    }
  }

  /// A long committed string is paced onto a slow link: a few writes at a
  /// time, later typing behind it, a press or Stop dropping the rest, and the
  /// link up throughout.
  private static func pacedText() async throws {
    let (session, _, link) = try await connected()
    let focus = MirrorRouteFocus(macId: "A")
    session.registerControlFocus(focus)
    session.viewCallbackOwner = UUID()
    session.canPresentControl = { true }
    let view = AppShareMirrorView()
    session.liveViewHost = view
    check(session.installAdmissionSource { 3 }, "Paced text: sequence 3 is the next admission")
    link.list(offer(1, active: false))
    let start = Task { try await session.shareScreen(displayId: nil, preferences: auto) }
    await link.attempted.wait()
    link.list(offer(2, consent: "offered"))
    let grant = session.pictureGrant(owner: link.owner)!
    session.surfaceAccepted(grant, sequence: 1, size: size)
    try await start.value
    let owner = session.ownerToken!
    let revision = session.sources.controlRevision!
    try await session.requestControl(owner: owner, focus: focus, revision: revision, isAppActive: { true })
    link.list(offer(3, consent: "pending"))
    link.list(offer(4, control: true))
    session.surfaceAccepted(grant, sequence: 2, size: size)
    session.surfaceAccepted(grant, sequence: 3, size: size)
    check(session.controlInputArmed, "Paced text: control is armed")
    let stroke = session.beginKeyboardStroke(from: view, registration: session.viewCallbackOwner)!
    let closes = link.closes
    let paste = (0..<200).map { "line \($0)\n" }.joined()
    let pasteEvents = MirrorCommittedText.events(paste)

    // 200 lines on a held link: the paste is paced, not dumped.
    let hold = Signal()
    link.holdWrites = hold
    link.heldWriteEntered = Signal()
    let pasteStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    // The first write must enter the slow link; a paste that takes the whole
    // queue closes it instead, which is the fault this test pins.
    var entered = false
    for _ in 0..<2_000 {
      if link.heldWriteEntered.hasFired { entered = true; break }
      if link.closing.hasFired { break }
      await Task.yield()
    }
    check(!link.closing.hasFired && link.closes == closes, "Paced text never closes the link")
    check(entered, "The first piece reaches the slow link")
    await link.heldWriteEntered.wait()
    // Typing during the paste waits behind it.
    stroke.send(committedText: MirrorCommittedText.events("typed"))
    let done = Signal()
    link.didWrite = { _ in
      let written = link.writes.count - pasteStart
      if written == pasteEvents.count + 1 { done.fire() }
    }
    hold.fire()
    // Give a runaway close its turn before judging, after the held write
    // completes: pacing must leave the link alone even under a slow link.
    for _ in 0..<100 { await Task.yield() }
    check(link.closes == closes, "The link stays up through the paste")
    await done.wait()
    check(link.closes == closes, "The link stays up to the last piece")
    let texts = link.writes.dropFirst(pasteStart).compactMap { kind, payload -> String? in
      guard kind == .input, let payload,
        let object = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary,
        let text = (object["text"] as? NSDictionary)?["_0"] as? String
      else { return nil }
      return text
    }
    var expectedTexts: [String] = []
    for event in pasteEvents { if case let .text(text) = event { expectedTexts.append(text) } }
    expectedTexts.append("typed")
    check(texts == expectedTexts, "Every piece arrives in order, later typing last")

    // 64 KiB with a line break every 8 KiB.
    let big = String(repeating: String(repeating: "a", count: 8_191) + "\n", count: 8)
    check(big.utf8.count == MirrorCommittedText.maxEventBytes, "The 64 KiB text is exact")
    let bigEvents = MirrorCommittedText.events(big)
    let hold2 = Signal()
    link.holdWrites = hold2
    link.heldWriteEntered = Signal()
    let bigStart = link.writes.count
    stroke.send(committedText: bigEvents)
    await link.heldWriteEntered.wait()
    check(link.closes == closes, "64 KiB with line breaks keeps the link")
    let bigDone = Signal()
    link.didWrite = { _ in
      if link.writes.count == bigStart + bigEvents.count { bigDone.fire() }
    }
    hold2.fire()
    await bigDone.wait()
    check(link.closes == closes, "64 KiB arrives whole")

    // A tap in the middle drops the rest of the paste.
    let hold3 = Signal()
    link.holdWrites = hold3
    link.heldWriteEntered = Signal()
    let tapStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    await link.heldWriteEntered.wait()
    stroke.send(.pointer(action: "leftDown", x: 0.5, y: 0.5))
    let tapped = Signal()
    link.didWrite = { kind in
      guard kind == .input, let payload = link.writes.last?.1,
        let object = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary,
        object["pointer"] != nil
      else { return }
      tapped.fire()
    }
    hold3.fire()
    await tapped.wait()
    check(link.writes.count < tapStart + pasteEvents.count, "A press drops the rest of the paste")
    check(link.closes == closes, "The tap keeps the link")
    let released = Signal()
    link.didWrite = { kind in
      guard kind == .input, let payload = link.writes.last?.1,
        let object = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary,
        let pointer = object["pointer"] as? NSDictionary, pointer["_0"] as? String == "leftUp"
      else { return }
      released.fire()
    }
    stroke.send(.pointer(action: "leftUp", x: 0.5, y: 0.5))
    await released.wait()

    func keyEdge(_ write: (MirrorWireKind, Data?)) -> (usage: Int, down: Bool)? {
      guard write.0 == .input, let payload = write.1,
        let object = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary,
        let key = object["key"] as? NSDictionary,
        let usage = key["hidUsage"] as? Int, let down = key["down"] as? Bool
      else { return nil }
      return (usage, down)
    }
    func textPiece(_ write: (MirrorWireKind, Data?)) -> String? {
      guard write.0 == .input, let payload = write.1,
        let object = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary
      else { return nil }
      return (object["text"] as? NSDictionary)?["_0"] as? String
    }
    func keyEdges(from start: Int) -> [(index: Int, usage: Int, down: Bool)] {
      link.writes.indices.dropFirst(start).compactMap { index in
        guard let edge = keyEdge(link.writes[index]) else { return nil }
        return (index, edge.usage, edge.down)
      }
    }
    /// Waits until the link stops writing, bounded, so a stalled paste fails
    /// the check instead of hanging the probe.
    func settleWrites() async {
      var last = -1
      var stable = 0
      for _ in 0..<20_000 {
        await Task.yield()
        let count = link.writes.count
        if count == last {
          stable += 1
          if stable >= 200 { return }
        } else {
          stable = 0
          last = count
        }
      }
    }
    let pasteTexts: [String] = pasteEvents.compactMap { event in
      guard case let .text(text) = event else { return nil }
      return text
    }

    // A key pressed during a paste is handed over whole and behind it: no up
    // may overtake its down, and no key may stay down after the paste. The
    // Mac repeats a held key by itself, so a stranded down would repeat.
    let hold5 = Signal()
    link.holdWrites = hold5
    link.heldWriteEntered = Signal()
    let keyStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    await link.heldWriteEntered.wait()
    let presses: [(usage: UInt32, modifiers: UInt32)] = [
      (MirrorHID.backspace, 0), (MirrorHID.returnKey, 0), (MirrorHID.escape, 0),
      (6, MirrorHID.command),
    ]
    for (usage, modifiers) in presses {
      stroke.send(.key(hidUsage: usage, down: true, modifiers: modifiers))
      stroke.send(.key(hidUsage: usage, down: false, modifiers: modifiers))
    }
    hold5.fire()
    await settleWrites()
    let edges = keyEdges(from: keyStart)
    var heldUsages: Set<Int> = []
    for edge in edges {
      if edge.down {
        check(!heldUsages.contains(edge.usage), "No key goes down twice: \(edge.usage)")
        heldUsages.insert(edge.usage)
      } else {
        check(heldUsages.remove(edge.usage) != nil, "Every key up follows its down: \(edge.usage)")
      }
    }
    check(heldUsages.isEmpty, "No key stays down after the paste: \(heldUsages.sorted())")
    if let lastText = link.writes.indices.dropFirst(keyStart).last(where: { textPiece(link.writes[$0]) != nil }) {
      for (usage, _) in presses {
        if let down = edges.last(where: { $0.usage == Int(usage) && $0.down }) {
          check(down.index > lastText, "Pressed key \(usage) waits behind the paste")
        } else {
          check(false, "Pressed key \(usage) went down")
        }
      }
    }
    check(link.closes == closes, "Keys during a paste keep the link")
    link.didWrite = nil

    // A pointer move, a hover and a scroll carry no keyboard lifetime: they
    // must not cut the paste short.
    let hold6 = Signal()
    link.holdWrites = hold6
    link.heldWriteEntered = Signal()
    let pointerStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    await link.heldWriteEntered.wait()
    let pointerStroke = session.beginControlStroke(
      from: view, registration: session.viewCallbackOwner)!
    pointerStroke.send(.pointer(action: "move", x: 0.2, y: 0.2))
    let hoverStroke = session.beginControlStroke(
      from: view, registration: session.viewCallbackOwner, hover: true)!
    hoverStroke.send(.pointer(action: "move", x: 0.3, y: 0.3))
    pointerStroke.send(.scroll(x: 0.4, y: 0.4, dx: 10, dy: 10))
    hold6.fire()
    await settleWrites()
    let textsAfterPointer = link.writes.dropFirst(pointerStart).compactMap(textPiece)
    check(textsAfterPointer == pasteTexts, "Pointer move, hover and scroll keep the paste going")
    check(link.closes == closes, "Pointer strokes keep the link")
    link.didWrite = nil

    // A held key-row key is refused while text waits: its down would be queued
    // without its repeat acknowledgement, and its up would go out first.
    let hold7 = Signal()
    link.holdWrites = hold7
    link.heldWriteEntered = Signal()
    let repeatStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    await link.heldWriteEntered.wait()
    let keyOwner = session.ownerToken!
    let keyRevision = session.sources.controlRevision!
    var stillHeld = true
    let repeatTask = Task {
      try await session.sendKey(
        owner: keyOwner, focus: focus, hidUsage: MirrorHID.escape, modifiers: 0,
        revision: keyRevision, repeating: { stillHeld })
    }
    // Let the refusal reach the write queue before the held link is released.
    for _ in 0..<100 { await Task.yield() }
    hold7.fire()
    let repeatFailure = await errorCode(repeatTask)
    await settleWrites()
    check(repeatFailure == "notOffered", "A held key-row key is refused while text waits")
    check(
      keyEdges(from: repeatStart).allSatisfy { $0.usage != Int(MirrorHID.escape) },
      "The refused repeat wrote no key edge")
    stillHeld = false
    link.didWrite = nil

    // A refused piece ends the paste at its tail: the rest is dropped, never
    // typed after a hole. The piece already on the wire is not recalled.
    let hold8 = Signal()
    link.holdWrites = hold8
    link.heldWriteEntered = Signal()
    let refusedStart = link.writes.count
    let overlong = MirrorInput.text(
      String(repeating: "a", count: MirrorCommittedText.maxEventBytes + 1))
    stroke.send(committedText: [overlong, .text("after")])
    hold8.fire()
    await settleWrites()
    let afterRefusal = link.writes.dropFirst(refusedStart).compactMap(textPiece)
    check(!afterRefusal.contains("after"), "A refused piece ends the paste, never a gap")
    check(link.closes == closes, "A refused piece keeps the link")
    link.holdWrites = nil
    link.didWrite = nil

    // Stop in the middle drops the rest and keeps the link.
    let hold4 = Signal()
    link.holdWrites = hold4
    link.heldWriteEntered = Signal()
    let stopStart = link.writes.count
    stroke.send(committedText: pasteEvents)
    await link.heldWriteEntered.wait()
    let stop = Task {
      try await session.stopControl(owner: owner, focus: focus, revision: revision, isAppActive: { true })
    }
    let stopped = Signal()
    link.didWrite = { kind in if kind == .viewerModeRequest { stopped.fire() } }
    hold4.fire()
    await stopped.wait()
    link.list(offer(5, consent: "offered"))
    _ = try? await stop.value
    check(link.closes == closes, "Stop keeps the link")
    check(link.writes.count - stopStart < pasteEvents.count, "Stop drops the rest of the paste")
    await session.disconnect()
  }

  private static func viewportWidths(_ link: FakeLink) -> [Double] {
    link.writes.filter { $0.0 == .viewport }.map { _, payload in
      let body = try! JSONSerialization.jsonObject(with: payload!) as! [String: Any]
      return body["width"] as! Double
    }
  }

  private static func runShare(
    _ session: MirrorSession, on link: FakeLink, layoutsBeforeAck: Bool = false
  ) async throws -> MirrorSession.PictureGrant {
    if layoutsBeforeAck {
      session.paneDidChange(.init(width: 600, height: 500), displayFPS: 60, localCursor: true)
    }
    link.list(offer(1, active: false))
    let start = Task { try await session.shareScreen(displayId: nil, preferences: auto) }
    await link.attempted.wait()
    let body = try JSONSerialization.jsonObject(with: link.writes[0].1!) as? [String: Any]
    check(link.writes[0].0 == .viewerModeRequest && body?["control"] as? Bool == false, "Explicit view-only")
    check(session.pictureGrant(owner: link.owner) == nil, "No grant before host acceptance")
    link.list(offer(2))
    let grant = session.pictureGrant(owner: link.owner)!
    check(session.share == .starting(target: "screen") && session.lastFrame == nil, "Host grant is not surface readiness")
    session.surfaceAccepted(.init(owner: grant.owner, generation: grant.generation - 1, scope: grant.scope),
      sequence: 1, size: size)
    check(session.lastFrame == nil, "Stale surface acknowledgment")
    let hold = Signal()
    let viewportWritten = Signal()
    if layoutsBeforeAck {
      check(link.attempts == [.viewerModeRequest], "No viewport during start or stale ack")
      link.holdWrites = hold
      link.didWrite = { kind in if kind == .viewport { viewportWritten.fire() } }
    }
    session.surfaceAccepted(grant, sequence: 1, size: size)
    try await start.value
    check(session.share == .sharingScreen(displayId: nil, picture: size) && grant.display == displayA,
      "Default selection keeps its nil id and the grant records the accepted display")
    if layoutsBeforeAck {
      await link.heldWriteEntered.wait()
      check(viewportWidths(link).isEmpty, "Viewport waits for the held link")
      session.paneDidChange(.init(width: 640, height: 500), displayFPS: 60, localCursor: true)
      session.paneDidChange(.init(width: .infinity, height: 500), displayFPS: 60, localCursor: true)
      hold.fire()
      await viewportWritten.wait()
      check(viewportWidths(link) == [640], "First ack sends only the latest valid pane")
      link.holdWrites = nil
      link.heldWriteEntered = Signal()
      link.writeFinished = Signal()
    }
    return grant
  }

  private static func errorCode(_ task: Task<Void, Error>) async -> String? {
    do { try await task.value; return nil }
    catch let failure as MirrorModuleError { return failure.code }
    catch { return "unexpected" }
  }

  private static func errorMessage(_ task: Task<Void, Error>) async -> String? {
    do { try await task.value; return nil }
    catch let failure as MirrorModuleError { return failure.message }
    catch { return "unexpected" }
  }

  private static func streamChoices() async throws {
    let (session, _, link) = try await connected()
    let focus = MirrorRouteFocus(macId: "A")
    session.registerControlFocus(focus)
    session.viewCallbackOwner = UUID()
    session.canPresentControl = { true }
    check(session.installAdmissionSource { 3 }, "Sequence 3 is the next decoder admission")
    let manual = MirrorStreamPreferences(selection: ["maxFrameRate": 30, "maxStreamLongEdge": 3840])!
    let mixed = MirrorStreamPreferences(maxFrameRate: 0, maxStreamLongEdge: 1920)!
    func nextWrite() -> Signal {
      let signal = Signal()
      link.didWrite = { _ in signal.fire() }
      return signal
    }
    func body() -> NSDictionary {
      try! JSONSerialization.jsonObject(with: link.writes.last!.1!) as! NSDictionary
    }

    link.list(offer(1, active: false))
    let held = Signal()
    link.holdWrites = held
    let start = Task {
      try await session.shareScreen(displayId: nil, preferences: manual, displayFPS: 120)
    }
    await link.heldWriteEntered.wait()
    session.streamPreferencesDidChange(auto, owner: link.owner)
    let selected = nextWrite()
    link.holdWrites = nil
    held.fire()
    await selected.wait()
    check(link.writes.count == 1 && body()["autoFPS"] as? Bool == true
      && body()["fps"] as? Int == 120 && body()["maxStreamLongEdge"] == nil,
      "A held selection commits only the latest pair without a pane")
    session.paneDidChange(size, displayFPS: 120, localCursor: true)
    session.streamPreferencesDidChange(manual, owner: link.owner)
    check(viewportWidths(link).isEmpty, "No update before the picture grant")
    let early = nextWrite()
    link.heldWriteEntered = Signal()
    let heldUpdate = Signal()
    link.holdWrites = heldUpdate
    session.streamPreferencesDidChange(mixed, owner: link.owner)
    link.list(offer(2, consent: "offered"))
    await link.heldWriteEntered.wait()
    session.streamPreferencesDidChange(manual, owner: link.owner)
    link.holdWrites = nil
    heldUpdate.fire()
    await early.wait()
    let grant = session.pictureGrant(owner: link.owner)!
    check(link.writes.count == 2 && link.writes.last?.0 == .viewport && body() == [
      "width": 1440, "height": 900, "fps": 30, "maxStreamLongEdge": 3840,
      "localCursor": true, "mirrorPictureScope": picture,
    ], "One scoped update before the first frame, with no control fields")
    check(session.lastFrame == nil && session.share == .starting(target: "screen")
      && session.sources.controlState == nil && !session.controlInputArmed,
      "An early update grants no readiness or input")
    let replay = nextWrite()
    check(session.surfaceAccepted(grant, sequence: 1, size: size), "Admit the first picture")
    try await start.value
    await replay.wait()
    check(viewportWidths(link) == [1440, 1440], "First frame still replays the pane")

    let owner = session.ownerToken!
    let revision = session.sources.controlRevision!
    try await session.requestControl(owner: owner, focus: focus, revision: revision, isAppActive: { true })
    link.list(offer(3, consent: "pending"))
    let updated = nextWrite()
    session.streamPreferencesDidChange(mixed, owner: link.owner)
    await updated.wait()
    check(body()["autoFPS"] as? Bool == true && body()["maxStreamLongEdge"] as? Int == 1920
      && body()["mirrorPictureScope"] as? String == picture && body()["control"] == nil
      && session.sources.controlRevision == revision && !session.controlInputArmed,
      "Changing limits preserves the pending approval and picture")
    link.list(offer(4, control: true))
    session.surfaceAccepted(grant, sequence: 2, size: size)
    check(!session.controlInputArmed, "A pre-grant frame cannot arm input")
    session.surfaceAccepted(grant, sequence: 3, size: size)
    check(session.controlInputArmed, "A post-grant frame can arm input")
    // A Show in flight followed by a Hide ends hidden: the later press wins.
    let keyboardView = AppShareMirrorView()
    session.liveViewHost = keyboardView
    let showRevision = session.sources.controlRevision!
    try session.setKeyboard(
      owner: owner, focus: focus, visible: true, revision: showRevision, isAppActive: { true })
    check(
      keyboardView.keyboardRequests == [true] && session.sources.controlKeyboard,
      "An armed presentation can Show the keyboard")
    try? session.dismissLocalKeyboard(owner: owner + "-old")
    check(keyboardView.keyboardRequests == [true] && session.sources.controlKeyboard,
      "A delayed local Hide cannot dismiss a replacement owner's keyboard")
    try session.setKeyboard(
      owner: owner, focus: focus, visible: false, revision: showRevision, isAppActive: { true })
    check(
      keyboardView.keyboardRequests == [true, false] && !session.sources.controlKeyboard,
      "A Hide after a Show in flight ends hidden")

    for stallDown in [true, false] {
      let gate = Signal()
      link.heldWriteEntered = Signal()
      link.holdWrites = stallDown ? gate : nil
      let start = link.writes.count
      link.didWrite = { kind in if kind == .input { link.holdWrites = gate } }
      var held = true
      var finished = false
      let tap = Task {
        defer { finished = true }
        try await session.sendKey(owner: owner, focus: focus, hidUsage: 76, modifiers: 0,
          revision: showRevision, repeating: { held })
      }
      await link.heldWriteEntered.wait()
      check(!finished, "No repeat acknowledgement ahead of the stalled write")
      held = false
      gate.fire()
      let failure = await errorCode(tap)
      let edges = link.writes.dropFirst(start).compactMap { kind, payload -> Bool? in
        guard kind == .input, let payload,
          let event = try? JSONSerialization.jsonObject(with: payload) as? NSDictionary
        else { return nil }
        return (event["key"] as? NSDictionary)?["down"] as? Bool
      }
      check(edges == (stallDown ? [] : [true, false]), "Release drops only uncommitted pairs")
      check((failure != nil) == stallDown, "Only a complete pair succeeds")
      link.holdWrites = nil
      link.didWrite = nil
    }

    session.streamPreferencesDidChange(nil, owner: link.owner)
    let stopped = nextWrite()
    let stop = Task {
      try await session.stopControl(owner: owner, focus: focus, revision: revision, isAppActive: { true })
    }
    await stopped.wait()
    check(!session.controlInputArmed && body() == [
      "generation": "11111111-1111-4111-8111-111111111114", "mode": "mirror",
      "display": displayA, "control": false,
    ], "Unknown preferences never delay or decorate control Stop")
    link.list(offer(5, consent: "offered"))
    try await stop.value

    // Another device has control: the list names the hold, never an offer. One
    // touch answers that one list once and leaves no ask behind.
    func refusesClaim(_ label: String) {
      do {
        try session.takeControl(owner: owner, focus: focus, isAppActive: { true })
        check(false, label)
      } catch { check((error as? MirrorModuleError)?.code == "notOffered", label) }
    }
    refusesClaim("An ordinary offer is asked, never claimed")
    link.list(offer(6, hold: "taken"))
    check(session.sources.controlHold == "taken" && session.sources.controlState == nil,
      "A hold is never an offer")
    let claimed = nextWrite()
    try session.takeControl(owner: owner, focus: focus, isAppActive: { true })
    await claimed.wait()
    check(body() == [
      "generation": "11111111-1111-4111-8111-111111111116", "mode": "mirror",
      "display": displayA, "control": false, "mirrorControlConsent": 1,
    ], "A claim is the marked ask under the held list")
    refusesClaim("One list is claimed once")
    link.list(offer(6, hold: "taken"))
    check(session.sources.controlHold == "taken" && session.ownerToken == owner,
      "The same list may come again before the answer")
    link.list(offer(7, hold: "stopped"))
    check(session.sources.controlHold == "stopped", "Stop Control names itself")
    refusesClaim("A stopped device cannot claim")
    link.list(offer(8, hold: "later"))
    check(session.sources.controlHold == nil, "An unknown code is no hold")
    link.list(offer(9, consent: "offered", hold: "taken"))
    check(session.sources.controlHold == nil && session.sources.controlState == "available",
      "The Mac's offer ends the hold")
    await session.disconnect()
  }

  /// Hide is local, so it must outlive the grant, while its owner check and
  /// Show's every check stay. A Stop that leaves no owner still allows Hide; a
  /// different live owner does not.
  private static func keyboardOwnerRule() async throws {
    let (session, _, link) = try await connected()
    let owner = session.ownerToken!
    let view = AppShareMirrorView()
    session.liveViewHost = view

    func refuses(_ label: String, _ work: () throws -> Void) {
      do {
        try work()
        check(false, label)
      } catch let failure as MirrorModuleError {
        check(failure.code == "superseded" || failure.code == "notOffered", label)
      } catch {
        check(false, label)
      }
    }

    // A different live owner may not act for this connection.
    refuses("A replaced owner cannot Hide") {
      try session.setKeyboard(
        owner: owner + "-old", focus: nil, visible: false, revision: "spent",
        isAppActive: { true })
    }
    check(view.keyboardRequests.isEmpty, "A refused Hide never reaches the view")

    // Show keeps every lease, focus and revision check.
    refuses("Show with a spent revision is refused") {
      try session.setKeyboard(
        owner: owner, focus: nil, visible: true, revision: "spent", isAppActive: { true })
    }
    check(
      view.keyboardRequests.isEmpty && !session.sources.controlKeyboard,
      "A refused Show opens nothing")

    // Hide works for the live owner with the same spent revision, twice, and
    // sends nothing to the Mac.
    var writes = link.writes.count
    try session.setKeyboard(
      owner: owner, focus: nil, visible: false, revision: "spent", isAppActive: { true })
    try session.setKeyboard(
      owner: owner, focus: nil, visible: false, revision: "spent", isAppActive: { true })
    check(view.keyboardRequests == [false, false], "Repeating Hide is safe and reaches the view")
    check(link.writes.count == writes, "Hide sends no key press to the Mac")

    // Stop leaves no owner: Hide still works, Show is still refused.
    await session.disconnect()
    check(session.ownerToken == nil, "Stop left no owner")
    writes = link.writes.count
    try session.setKeyboard(
      owner: "spent-owner", focus: nil, visible: false, revision: "spent", isAppActive: { true })
    check(view.keyboardRequests == [false, false, false], "Hide after Stop reaches the view")
    try session.dismissLocalKeyboard(owner: nil)
    check(view.keyboardRequests == [false, false, false, false], "Ownerless fallback Hide after Stop")
    refuses("Show after Stop is refused") {
      try session.setKeyboard(
        owner: "spent-owner", focus: nil, visible: true, revision: "spent", isAppActive: { true })
    }
    check(link.writes.count == writes, "Neither press wrote to the Mac")
  }

  private static func retiredChoices() async throws {
    let manual = MirrorStreamPreferences(maxFrameRate: 120, maxStreamLongEdge: 0)!
    for reason in ["stop", "scope", "retry"] {
      let (session, transport, scheduler) = try await reconnecting()
      let link = transport.links[0]
      link.list(offer(1, active: false))
      session.paneDidChange(size, displayFPS: 60, localCursor: true)
      let start = Task { try await session.shareScreen(displayId: nil, preferences: auto) }
      await link.attempted.wait()
      let blocked = Signal()
      link.holdWrites = blocked
      link.list(offer(2))
      session.streamPreferencesDidChange(manual, owner: link.owner)
      await link.heldWriteEntered.wait()
      let grant = session.pictureGrant(owner: link.owner)!
      switch reason {
      case "scope": link.list(offer(3, scopeID: secondPicture))
      case "retry":
        link.goodbye(mayReconnect: true)
        scheduler.fire()
        await waitFor(session, isConnected)
      default: await session.stopSharing()
      }
      blocked.fire()
      await link.writeFinished.wait()
      check(await errorCode(start) != nil && viewportWidths(link).isEmpty
        && !session.surfaceAccepted(grant, sequence: 1, size: size),
        "Held viewport and late frame rejected after \(reason)")
      if reason != "retry" { continue }
      let replacement = transport.links[1]
      check(session.streamPreferences == nil, "Retry clears the pair but retains measured geometry")
      replacement.list(offer(1, active: false))
      for fields: [String: Any] in [
        ["maxFrameRate": 0], ["maxStreamLongEdge": 0],
        ["maxFrameRate": false, "maxStreamLongEdge": 0],
        ["maxFrameRate": 30, "maxStreamLongEdge": 999],
      ] {
        let pair = MirrorStreamPreferences(selection: fields)
        check(pair == nil, "Missing or invalid values stay unknown")
        let unknown = Task { try await session.shareScreen(displayId: nil, preferences: pair) }
        check(await errorCode(unknown) == "notOffered" && replacement.attempts.isEmpty,
          "No stale choice after retry")
      }
      let fresh = Task { try await session.shareScreen(displayId: nil, preferences: manual) }
      await replacement.attempted.wait()
      session.streamPreferencesDidChange(auto, owner: link.owner)
      let body = try JSONSerialization.jsonObject(with: replacement.writes[0].1!) as! NSDictionary
      check(body["fps"] as? Int == 60 && body["autoFPS"] == nil && body["maxStreamLongEdge"] == nil,
        "Manual rate capped by display with independent Auto resolution")
      replacement.list(offer(2))
      let current = session.pictureGrant(owner: replacement.owner)!
      let drained = Signal()
      replacement.didWrite = { _ in drained.fire() }
      session.requestKeyframe(origin: current)
      await drained.wait()
      check(replacement.attempts == [.viewerModeRequest, .keyframeRequest],
        "The old epoch cannot change the pending choice")
      await session.stopSharing()
      _ = await errorCode(fresh)
    }
  }

  private static func mainPath() async throws {
    let (session, transport, link) = try await connected()
    let grant = try await runShare(session, on: link, layoutsBeforeAck: true)
    let firstFrame = session.lastFrame?.id
    let regrantWritten = Signal()
    link.didWrite = { _ in regrantWritten.fire() }
    let regrant = Task { try await session.shareScreen(displayId: displayA, control: true) }
    await regrantWritten.wait()
    link.list(offer(3, control: true))
    try await regrant.value
    check(session.lastFrame?.id == firstFrame && session.pictureGrant(owner: link.owner) == grant,
      "Matching Control regrant preserves the picture")
    let switchWritten = Signal()
    link.didWrite = { _ in switchWritten.fire() }
    let change = Task { try await session.shareScreen(displayId: displayB, preferences: auto) }
    await switchWritten.wait()
    session.paneDidChange(.init(width: 680, height: 540), displayFPS: 60, localCursor: true)
    session.surfaceAccepted(grant, sequence: 2, size: .init(width: 100, height: 200))
    check(session.lastFrame?.size == size, "Old picture cannot acknowledge a switch")
    check(viewportWidths(link) == [640], "No viewport while a display switch is pending")
    let rejectedReplay = Signal()
    link.didWrite = { kind in if kind == .viewport { rejectedReplay.fire() } }
    link.list(offer(4, note: true, control: true))
    check(await errorCode(change) == "notOfferedNote", "Rejected display")
    check(await errorMessage(change) == "Rejected", "The Mac's note reaches the failure")
    check(session.lastFrame?.id == firstFrame && session.pictureGrant(owner: link.owner) == grant,
      "Rejected display preserves old picture and grant")
    await rejectedReplay.wait()
    check(viewportWidths(link) == [640, 680], "Rejected switch replays deferred pane for the old grant")
    session.paneDidChange(.init(width: 680, height: 540), displayFPS: 60, localCursor: true)

    let acceptedWrite = Signal()
    link.didWrite = { kind in if kind == .viewerModeRequest { acceptedWrite.fire() } }
    let acceptedSwitch = Task { try await session.shareScreen(displayId: displayB, preferences: auto) }
    await acceptedWrite.wait()
    link.list(offer(5, display: displayB, scopeID: secondPicture))
    let newGrant = session.pictureGrant(owner: link.owner)!
    check(newGrant != grant && viewportWidths(link) == [640, 680], "New grant waits for its own surface ack")
    let acceptedReplay = Signal()
    link.didWrite = { kind in if kind == .viewport { acceptedReplay.fire() } }
    session.surfaceAccepted(newGrant, sequence: 1, size: size)
    try await acceptedSwitch.value
    check(
      session.share == .sharingScreen(displayId: displayB, picture: size),
      "Equal-sized display switch publishes the accepted display")
    await acceptedReplay.wait()
    check(viewportWidths(link) == [640, 680, 680], "New grant replays the same pane exactly once")
    link.didWrite = nil

    let holdWrite = Signal()
    link.holdWrites = holdWrite
    session.paneDidChange(.init(width: 700, height: 600), displayFPS: 60, localCursor: true)
    session.sendInput(Data([1]))
    await link.heldWriteEntered.wait()
    let holdClose = Signal()
    link.holdClose = holdClose
    let stop = Task { await session.stopSharing(expectedEpoch: link.owner) }
    await link.closing.wait()
    check(link.closes == 0, "Stop awaits the held published link's close")
    stop.cancel()
    let opening = Signal()
    let holdOpen = Signal()
    transport.opening = opening
    transport.holdOpen = holdOpen
    let reconnect = Task { try await session.connect(macId: "B", macName: "B") }
    await opening.wait()
    let replacement = transport.links[1]
    link.list(offer(5))
    replacement.list(offer(5), owner: link.owner)
    check(!session.sources.screenOffered, "Old owner cannot populate replacement offer")
    holdWrite.fire()
    holdClose.fire()
    await link.writeFinished.wait()
    await stop.value
    holdOpen.fire()
    _ = try await reconnect.value
    check(link.closes == 1 && replacement.closes == 0, "Delayed cancelled Stop closes only A")
    check(replacement.writes.isEmpty && link.writes.map { $0.0 } == [
      .viewerModeRequest, .viewport, .viewerModeRequest, .viewerModeRequest, .viewport, .viewerModeRequest, .viewport
    ], "No stale viewport, input, or global none")
    check(session.connection == .connected(macId: "B", macName: "B"), "Old close cannot publish on B")
  }

  private static func failurePath() async throws {
    let (session, _, link) = try await connected()
    let unsupportedWriteHold = Signal()
    link.holdWrites = unsupportedWriteHold
    for (note, expected) in [("permission:screenRecording", "screenRecording"),
                             ("permission:accessibility", "accessibility"),
                             ("permission:accessibility ", nil), ("Rejected", nil)] {
      link.list(offer(1, active: false, note: true).replacingOccurrences(of: "Rejected", with: note))
      check(session.sources.deniedPermission == expected, "Only exact Mac permission codes cross Sources")
    }
    let words = MirrorViewerModeState(
      generation: "11111111-1111-4111-8111-111111111111", offered: [], active: nil,
      note: "The video encoder stopped.", mirror: nil, singleWindow: nil, terminalConsent: nil)
    check(words.spokenNote == "The video encoder stopped.", "The Mac's words cross as sent")
    for silent in ["permission:screenRecording", " permission:accessibility ", "  ", ""] {
      let state = MirrorViewerModeState(
        generation: "11111111-1111-4111-8111-111111111111", offered: [], active: nil,
        note: silent, mirror: nil, singleWindow: nil, terminalConsent: nil)
      check(state.spokenNote == nil, "A token or blank note is not the Mac's words")
    }
    let refusal = #"{"macName":"Fixture","windows":[],"scopedWindow":true,"active":{"none":{}},"viewerModes":{"generation":"22222222-2222-4222-8222-222222222222","offered":["windows"],"note":"permission:screenRecording","singleWindow":{"version":2,"phase":"pending","request":"11111111-1111-4111-8111-111111111111","choices":[]}}}"#
    let denied = try JSONDecoder().decode(MirrorWindowList.self, from: Data(refusal.utf8))
    check(denied.viewerModes?.deniedPermission == "screenRecording", "Empty window refusal")
    let unknown = refusal.replacingOccurrences(of: "screenRecording", with: "unknown")
    check((try? JSONDecoder().decode(MirrorWindowList.self, from: Data(unknown.utf8))) == nil,
      "Unknown notes do not open the closed window envelope")
    link.list(offer(1, active: false))
    check(session.sources.screenOffered && !session.sources.devicePicker, "Window share stays hidden")
    let window = Task { try await session.shareWindow(offerId: "offer", choiceId: "choice") }
    let windowID = Task { try await session.shareWindowId(123) }
    check(await errorCode(window) == "notOffered", "Window choice refused before sending")
    check(await errorCode(windowID) == "notOffered", "Window ID refused before sending")
    link.list(legacyList)
    check(!session.sources.screenOffered && !session.sources.devicePicker, "Unnegotiated list withdraws Share")
    let legacyStart = Task { try await session.shareScreen(displayId: nil) }
    check(await errorCode(legacyStart) == "notOffered", "Legacy Desktop refused before sending")
    check(link.attempts.isEmpty && link.writes.isEmpty, "Unsupported shares never reach the held link")
    unsupportedWriteHold.fire()
    link.holdWrites = nil
    _ = try await runShare(session, on: link)
    let blocked = Signal()
    link.holdWrites = blocked
    session.paneDidChange(.init(width: 700, height: 600), displayFPS: 60, localCursor: true)
    await link.heldWriteEntered.wait()
    let control = Task { try await session.shareScreen(displayId: displayA, control: true) }

    let (expiring, transport, expiringLink) = try await connected()
    let holdClose = Signal()
    expiringLink.holdClose = holdClose
    expiringLink.list(offer(1, active: false))
    let firstPicture = Task { try await expiring.shareScreen(displayId: nil, preferences: auto) }
    await expiringLink.attempted.wait()
    let (timeoutSession, _, timeoutLink) = try await connected()
    let timeoutPublished = Signal()
    timeoutSession.onConnection = { connection in
      if connection == .closed(macId: "A", reason: "timeout", message: nil) {
        timeoutPublished.fire()
      }
    }
    timeoutLink.list(offer(1, active: false))
    let timeOut = Task { try await timeoutSession.shareScreen(displayId: nil, preferences: auto) }
    await timeoutLink.attempted.wait()
    timeoutSession.paneDidChange(size, displayFPS: 60, localCursor: true)
    timeoutSession.streamPreferencesDidChange(
      MirrorStreamPreferences(maxFrameRate: 30, maxStreamLongEdge: 3840), owner: timeoutLink.owner)
    let late = Signal()
    timeoutLink.holdWrites = late
    timeoutLink.list(offer(2))
    await timeoutLink.heldWriteEntered.wait()
    check(await errorCode(control) == "timeout", "Queued regrant expires")
    let drained = Signal()
    link.didWrite = { [weak link] kind in
      if kind == .viewport, link?.writes.filter({ $0.0 == .viewport }).count == 1 { drained.fire() }
    }
    blocked.fire()
    session.paneDidChange(.init(width: 800, height: 600), displayFPS: 60, localCursor: true)
    await drained.wait()
    link.didWrite = nil
    check(link.writes.filter { $0.0 == .viewerModeRequest }.count == 1, "Expired regrant sends zero packets")
    check(viewportWidths(link) == [800], "Released stale viewport cannot overtake the latest pane")
    link.list(legacyList)
    await link.closeFinished.wait()
    check(!session.sources.screenOffered && link.closes == 1, "Unnegotiated withdrawal closes the running link")
    check(await errorCode(firstPicture) == "timeout", "Start deadline")
    await expiringLink.closing.wait()
    _ = try await expiring.connect(macId: "B", macName: "B")
    holdClose.fire()
    await expiringLink.closeFinished.wait()
    check(expiringLink.closes == 1 && transport.links[1].closes == 0, "Expiry closes only its link across reconnect")

    check(await errorCode(timeOut) == "timeout", "Start deadline without reconnect")
    await timeoutPublished.wait()
    late.fire()
    await timeoutLink.writeFinished.wait()
    check(viewportWidths(timeoutLink).isEmpty, "No viewport commits past the original deadline")
    check(timeoutLink.closes == 1, "Closed timeout published after one close")
  }

  private static let waiting = #"{"macName":"Fixture","windows":[],"active":{"none":{}},"scopedWindow":true,"pointerTilt":1}"#
  private static let offered = #"{"macName":"Fixture","windows":[],"active":{"none":{}},"scopedWindow":true,"viewerModes":{"generation":"11111111-1111-4111-8111-111111111111","offered":["mirror","windows"]}}"#

  private static func viewOnlyAdmission() async throws {
    let session = MirrorSession(viewOnly: true)
    let transport = FakeTransport()
    session.transport = transport
    var bindings: [MirrorSession.PictureGrant] = []
    check(session.installPictureBinding { grant in
      if let grant { bindings.append(grant) }
      return true
    }, "Install picture binding")
    let token = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: token)
    let link = transport.links[0]
    link.list(waiting)
    link.receive(MirrorInbound(owner: link.owner, kind: .macInfo, payload: Data()))
    link.list(waiting)
    check(session.ownerToken == token && session.sources == .init(), "Repeated catalogs keep the owner without an offer")
    let early = Task { try await session.shareScreen(displayId: nil) }
    check(await errorCode(early) == "notOffered", "Waiting grants nothing")
    link.list(offered)
    check(session.sources == .init(screenOffered: true), "Default screen only")
    let control = Task { try await session.shareScreen(displayId: nil, control: true) }
    check(await errorCode(control) == "notOffered", "No Control")
    check(link.attempts.isEmpty && bindings.isEmpty, "No automatic action")
    let start = Task { try await session.shareScreen(displayId: nil, preferences: auto, expectedOwner: token) }
    await link.attempted.wait()
    check(link.writes.map { $0.0 } == [.viewerModeRequest], "One explicit kind 216")
    let request = try JSONSerialization.jsonObject(with: link.writes[0].1!) as? NSDictionary
    check(request == [
      "generation": "11111111-1111-4111-8111-111111111111", "mode": "mirror", "control": false,
      "fps": 60, "autoFPS": true,
    ], "View only, Auto uses the app display fallback before layout")
    link.list(offer(2))
    let grant = session.pictureGrant(owner: link.owner)!
    check(bindings == [grant] && grant.scope == picture && !session.sources.canControl, "Only the host's picture grant")
    check(session.surfaceAccepted(grant, sequence: 1, size: size), "Current picture accepted")
    try await start.value
    link.list(waiting)
    check(session.ownerToken == nil && link.attempts == [.viewerModeRequest], "Running withdrawal retires the owner")
    await link.closeFinished.wait()
  }

  /// A screen grant is bound to both catalog identities. The exact display
  /// and scope stay admitted; a valid replacement catalog that names another
  /// display under the same scope is refused, never inherited.
  private static func screenGrantIdentity() async throws {
    let (session, _, link) = try await connected()
    let grant = try await runShare(session, on: link)
    check(grant.display == displayA, "Screen grant records its accepted display")
    link.list(offer(3))
    check(session.pictureGrant(owner: link.owner) == grant, "Exact display and scope stay admitted")

    let closed = Signal()
    session.onConnection = { connection in
      if case .closed = connection { closed.fire() }
    }
    link.list(offer(4, display: displayB, scopeID: picture))
    // Admission is synchronous: the old grant is gone before any close lands.
    check(session.pictureGrant(owner: link.owner) == nil, "Same scope on another display admits nothing")
    check(session.share == .none, "Same scope on another display retires the picture")
    await closed.wait()
    if case let .closed(_, reason, _) = session.connection {
      check(reason == "refused", "Same scope on another display is refused")
    } else {
      check(false, "Same scope on another display closes")
    }
  }

  private static func viewOnlyRefusal() async throws {
    var now = ContinuousClock.now + .seconds(3600)
    let session = MirrorSession(viewOnly: true, offerNow: { now })
    let transport = FakeTransport()
    session.transport = transport
    let first = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: first)
    let old = transport.links[0]
    old.list(waiting)
    await session.releaseRoute(first)
    let second = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: second)
    let link = transport.links[1]
    link.list(waiting)
    now += .seconds(2)
    link.list(waiting)
    now += .seconds(1)
    check(!session.expireOfferWait(owner: old.owner), "Stale expiry cannot retire the replacement")
    old.list(offered)
    check(session.ownerToken == second && !session.sources.screenOffered, "Old offer ignored")
    link.list(offered)
    check(session.ownerToken == nil && !session.sources.screenOffered, "Late offer cannot outrun the original deadline")
    await link.closeFinished.wait()

    let malformed = waiting.dropLast() + #","viewerModes":null}"#
    for messages in [[String(malformed)], [offered, waiting], [waiting]] {
      _ = try await session.connect(macId: "A", macName: "A")
      let current = transport.links.last!
      for message in messages { current.list(message) }
      now += .seconds(3)
      let expired = session.expireOfferWait(owner: current.owner)
      check(expired == (messages == [waiting]) && session.ownerToken == nil, "Only pre-offer catalogs may wait")
      await current.closeFinished.wait()
    }
    check(transport.links.allSatisfy { $0.attempts.isEmpty && $0.closes == 1 }, "No stale writes or leaked links")
  }

  /// The fast-return rules: a stable link's first drop is immediate, a path
  /// change is held to the floor, a return to the app is immediate, and the
  /// Mac's own answer or a metered path is never hurried.
  private static func fastReturnRows() async throws {
    // S11: a stable link's first drop retries at once.
    do {
      let clock = ManualClock()
      let (session, transport, scheduler) = try await reconnecting(clock: clock)
      // The link finishes its whole stable window without a drop.
      clock.advance(by: .seconds(30))
      transport.links[0].goodbye(mayReconnect: true)
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S11 attempt 1")
      check(scheduler.pendingDelays == [.zero], "S11 no backoff after a stable link")
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.openCount == 2, "S11 dialed at once")
    }

    // S12: an unstable drop keeps the curve.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      transport.links[0].goodbye(mayReconnect: true)
      check(scheduler.pendingDelays == [.seconds(1)], "S12 the curve is kept")
      scheduler.fire()
      await waitFor(session, isConnected)
      check(transport.openCount == 2, "S12 dialed after 1 s")
    }

    // S13: a path change pulls the wait forward once per floor; a return has no floor.
    do {
      let clock = ManualClock()
      let (session, transport, scheduler) = try await reconnecting(clock: clock)
      session.reconnect.delay = { .seconds($0) }
      transport.links[0].goodbye(mayReconnect: true)
      check(scheduler.pendingDelays == [.seconds(1)], "S13 first wait")
      clock.advance(by: .milliseconds(100))
      session.networkPathChanged()
      check(scheduler.pendingDelays == [.zero], "S13 a path change dials at once")
      scheduler.fire()
      await waitFor(session, isConnected)

      transport.links[1].goodbye(mayReconnect: true)
      check(scheduler.pendingDelays == [.seconds(2)], "S13 next wait")
      clock.advance(by: .milliseconds(100))
      session.networkPathChanged()
      check(scheduler.pendingDelays == [.seconds(2)], "S13 inside the floor nothing changes")
      clock.advance(by: .milliseconds(1_900))
      session.networkPathChanged()
      check(scheduler.pendingDelays == [.zero], "S13 past the floor dials at once")
      scheduler.fire()
      await waitFor(session, isConnected)

      transport.links[2].goodbye(mayReconnect: true)
      check(scheduler.pendingDelays == [.seconds(3)], "S13 third wait")
      session.appReturnedToForeground()
      check(scheduler.pendingDelays == [.zero], "S13 a return dials at once")
      scheduler.fire()
      await waitFor(session, isConnected)
    }

    // S14: the Mac's own answer is never hurried, even after a stable window.
    do {
      let clock = ManualClock()
      let (session, transport, scheduler) = try await reconnecting(clock: clock)
      clock.advance(by: .seconds(30))
      transport.links[0].goodbye(mayReconnect: true, hostReason: "busy")
      check(session.connection == .reconnecting(macId: "A", attempt: 1), "S14 attempt 1")
      check(scheduler.pendingDelays == [.seconds(1)], "S14 a busy Mac keeps its backoff")
      session.networkPathChanged()
      session.appReturnedToForeground()
      check(scheduler.pendingDelays == [.seconds(1)], "S14 no fast retry for a host reason")
      scheduler.fire()
      await waitFor(session, isConnected)
    }

    // S15: a metered path still denies the retry.
    do {
      let (session, transport, scheduler) = try await reconnecting()
      session.reconnect.overlayCost = { .metered }
      transport.links[0].goodbye(mayReconnect: true)
      await waitFor(session, isClosed)
      check(!scheduler.isPending, "S15 no timer")
      check(transport.openCount == 1, "S15 no dial")
    }
  }

  /// The window artwork contract: the ask's exact bytes, every refusal, the
  /// clear rules, and a real bounded PNG decode.
  private static func windowArtwork() throws {
    let offer = "11111111-1111-4111-8111-111111111112"
    let generation = "22222222-2222-4222-8222-222222222223"
    let choice = "33333333-3333-4333-8333-333333333334"
    let other = "44444444-4444-4444-8444-444444444445"
    let signature = MirrorWindowArtworkStore.pngSignature
    func png(_ extra: Int = 64) -> Data { signature + Data(repeating: 0x5A, count: extra) }
    func body(offer: String = offer, choice: String = choice, image: Data) -> Data {
      Data(offer.utf8) + Data(choice.utf8) + image
    }

    // The ask: exactly four keys, once per generation, never for the offer itself.
    var asking = MirrorWindowArtworkStore()
    check(asking.begin(offer: offer, generation: generation, choices: [choice]), "Artwork: a new list")
    let ask = asking.ask()
    check(ask != nil, "Artwork: one ask")
    if let ask {
      let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ask)) as? NSDictionary
      check(
        encoded == ["action": "artwork", "kind": "icon", "offer": offer, "generation": generation],
        "Artwork: the ask's exact four keys")
    }
    check(asking.ask() == nil, "Artwork: no second ask for the same list")
    check(!asking.begin(offer: offer, generation: generation, choices: [choice]), "Artwork: a repeat keeps the list")
    check(asking.ask() == nil, "Artwork: a repeat asks nothing")
    let rotated = "22222222-2222-4222-8222-222222222224"
    asking.begin(offer: offer, generation: rotated, choices: [choice])
    check(asking.ask() != nil, "Artwork: a rotated generation may ask again")
    check(
      MirrorWindowArtworkRequest.make(offer: offer, generation: offer) == nil,
      "Artwork: the generation is never the offer")
    check(
      MirrorWindowArtworkRequest.make(offer: offer, generation: MirrorMirrorGrant.zeroUUID) == nil,
      "Artwork: no zero id")
    check(
      MirrorWindowArtworkRequest.make(offer: "NOT-A-UUID", generation: generation) == nil,
      "Artwork: canonical ids only")

    // Refusals: each bad body is dropped and reserves nothing.
    var live = MirrorWindowArtworkStore()
    live.begin(offer: offer, generation: generation, choices: [choice])
    check(live.reserve(body(offer: other, image: png())) == nil, "Artwork: another offer")
    check(live.reserve(body(choice: other, image: png())) == nil, "Artwork: another choice")
    check(live.reserve(body(image: signature.prefix(4))) == nil, "Artwork: shorter than an id pair and a PNG")
    check(live.reserve(body(image: Data(repeating: 0, count: 64))) == nil, "Artwork: no PNG signature")
    check(
      live.reserve(body(image: signature + Data(repeating: 0x5A, count: MirrorWindowArtworkStore.maxImage))) == nil,
      "Artwork: over one image")
    let first = live.reserve(body(image: png()))
    check(first != nil, "Artwork: a bounded PNG reserves")
    check(live.reserve(body(image: png())) == nil, "Artwork: at most one per choice")
    if let first {
      live.release(first)
      check(live.reserve(body(image: png())) != nil, "Artwork: a released choice is free again")
    }

    // The total bounds the batch, not one icon at a time.
    var full = MirrorWindowArtworkStore()
    let many = (0..<16).map { "33333333-3333-4333-8333-3333333333\(String(format: "%02x", $0))" }
    full.begin(offer: offer, generation: generation, choices: many)
    let big = signature + Data(repeating: 0x5A, count: MirrorWindowArtworkStore.maxImage - signature.count)
    var kept = 0
    for id in many {
      if full.reserve(body(choice: id, image: big)) != nil { kept += 1 }
    }
    check(kept == 15, "Artwork: the 262,144-byte total bounds the batch")

    // Commit, clear and a new list.
    var keeping = MirrorWindowArtworkStore()
    keeping.begin(offer: offer, generation: generation, choices: [choice])
    if let icon = keeping.reserve(body(image: png())) {
      keeping.commit(icon)
      check(keeping.accepted.count == 1 && keeping.accepted[0].choiceId == choice, "Artwork: one accepted")
      check(keeping.accepted[0].offerId == offer && keeping.accepted[0].kind == "icon", "Artwork: exact ids")
      check(keeping.accepted[0].uri.hasPrefix("data:image/png;base64,"), "Artwork: a drawable data URI")
      let encoded = String(keeping.accepted[0].uri.dropFirst("data:image/png;base64,".count))
      check(Data(base64Encoded: encoded) == icon.image, "Artwork: the URI carries the exact PNG")
    } else {
      check(false, "Artwork: a committed icon reserves")
    }
    keeping.clear()
    check(
      keeping.offer == nil && keeping.accepted.isEmpty && keeping.totalBytes == 0 && keeping.received.isEmpty,
      "Artwork: clear forgets everything")
    check(keeping.reserve(body(image: png())) == nil, "Artwork: nothing after clear")
    keeping.begin(offer: offer, generation: generation, choices: [choice])
    if let icon = keeping.reserve(body(image: png())) { keeping.commit(icon) }
    keeping.begin(offer: other, generation: generation, choices: [choice])
    check(keeping.accepted.isEmpty, "Artwork: a new list drops the old icons")

    // A real 96 by 96 PNG decodes; another size and a fake do not.
    if let exact = Self.png(96, 96), let wrong = Self.png(95, 96) {
      check(decodesWindowArtwork(exact, kind: "icon"), "Artwork: a 96 by 96 PNG decodes")
      check(!decodesWindowArtwork(wrong, kind: "icon"), "Artwork: another size is refused")
      check(
        !decodesWindowArtwork(Data(exact.prefix(exact.count / 2)), kind: "icon"),
        "Artwork: a cut-off PNG is refused")
    } else {
      check(false, "Artwork: could not make a PNG fixture")
    }
    check(
      !decodesWindowArtwork(signature + Data(repeating: 0, count: 64), kind: "icon"),
      "Artwork: a fake PNG is refused")

    // A still ask names its row: exactly five keys, once per row, never for an
    // unknown row, and a new list starts over.
    var stillAsking = MirrorWindowArtworkStore()
    check(stillAsking.begin(offer: offer, generation: generation, choices: [choice]), "Still: a new list")
    if let stillAsk = stillAsking.askStill(choice) {
      let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stillAsk)) as? NSDictionary
      check(
        encoded
          == [
            "action": "artwork", "kind": "still", "offer": offer, "generation": generation,
            "choice": choice,
          ],
        "Still: the ask's exact five keys")
    } else {
      check(false, "Still: one ask per row")
    }
    check(stillAsking.askStill(choice) == nil, "Still: no second ask for the same row")
    check(stillAsking.askStill(other) == nil, "Still: an unknown row asks nothing")
    check(
      MirrorWindowArtworkRequest.makeStill(offer: offer, generation: generation, choice: offer) == nil,
      "Still: the choice is never the offer")
    check(
      MirrorWindowArtworkRequest.makeStill(offer: offer, generation: generation, choice: generation)
        == nil,
      "Still: the choice is never the generation")
    check(
      MirrorWindowArtworkRequest.makeStill(
        offer: offer, generation: generation, choice: MirrorMirrorGrant.zeroUUID) == nil,
      "Still: no zero id")
    stillAsking.begin(offer: other, generation: generation, choices: [choice])
    check(stillAsking.askStill(choice) != nil, "Still: a new list starts over")

    // A JPEG reserves as a still beside the row's icon; repeats, wrong magic
    // and oversize bodies reserve nothing.
    let jpegSignature = MirrorWindowArtworkStore.jpegSignature
    func jpeg(_ extra: Int = 64) -> Data { jpegSignature + Data(repeating: 0x5A, count: extra) }
    var stills = MirrorWindowArtworkStore()
    stills.begin(offer: offer, generation: generation, choices: [choice])
    let reservedStill = stills.reserve(body(image: jpeg()))
    let reservedIcon = stills.reserve(body(image: png()))
    check(
      reservedStill?.kind == "still" && reservedIcon?.kind == "icon",
      "Still: a still and an icon reserve for one row")
    if let reservedStill, let reservedIcon {
      stills.commit(reservedStill)
      stills.commit(reservedIcon)
      check(
        stills.accepted.map(\.kind).sorted() == ["icon", "still"],
        "Still: both cross for one row")
      let stillUri = stills.accepted.first(where: { $0.kind == "still" })!.uri
      check(stillUri.hasPrefix("data:image/jpeg;base64,"), "Still: a drawable JPEG data URI")
      let encodedStill = String(stillUri.dropFirst("data:image/jpeg;base64,".count))
      check(
        Data(base64Encoded: encodedStill) == reservedStill.image,
        "Still: the URI carries the exact JPEG")
    } else {
      check(false, "Still: a still and an icon reserve for one row")
    }
    check(stills.reserve(body(image: jpeg())) == nil, "Still: at most one still per choice")
    check(
      stills.reserve(body(image: Data(repeating: 0, count: 64))) == nil,
      "Still: a body with no picture magic is refused")
    check(
      stills.reserve(
        body(image: jpegSignature + Data(repeating: 0x5A, count: MirrorWindowArtworkStore.maxImage))
      ) == nil,
      "Still: over one image is refused")

    // A real JPEG inside the 208 by 132 box decodes; a wider one does not, and
    // neither magic decodes as the other kind.
    if let boxed = Self.jpeg(208, 132), let wide = Self.jpeg(209, 132) {
      check(decodesWindowArtwork(boxed, kind: "still"), "Still: a boxed JPEG decodes")
      check(!decodesWindowArtwork(wide, kind: "still"), "Still: a wider JPEG is refused")
      check(
        !decodesWindowArtwork(Data(boxed.prefix(boxed.count / 2)), kind: "still"),
        "Still: a cut-off JPEG is refused")
      check(
        !decodesWindowArtwork(boxed, kind: "icon"), "Still: a JPEG never decodes as an icon")
    } else {
      check(false, "Still: could not make a JPEG fixture")
    }
    check(!decodesWindowArtwork(jpeg(), kind: "still"), "Still: a fake JPEG is refused")
  }

  /// The live path: one ask per published choices list, a bounded icon from the
  /// live offer, a drop for a foreign one, and the cache gone at choose.
  private static func windowArtworkFlow() async throws {
    let transport = FakeTransport()
    let session = MirrorSession(viewOnly: true)
    session.transport = transport
    check(session.installPictureBinding { _ in true }, "Artwork flow: picture binding")
    let lifecycle = MirrorModuleLifecycle()
    let module = UUID()
    lifecycle.activate(module)
    let admission = try lifecycle.admission(for: module).get()
    let selection = MirrorHomeSelection(
      revision: "revision", current: { true }, observe: { _ in {} }, removed: {})
    let token = try session.prepareRoute(macId: "A", selection: selection, admission: admission)
    _ = try await session.connectRoute(macId: "A", attempt: token, admission: admission)
    let link = transport.links[0]
    let focus = MirrorRouteFocus(macId: "A")
    let offer = "11111111-1111-4111-8111-111111111112"
    let generation = "22222222-2222-4222-8222-222222222223"
    let choice = "33333333-3333-4333-8333-333333333334"
    let other = "44444444-4444-4444-8444-444444444445"
    let idle = #""macName":"Fixture","windows":[],"scopedWindow":true,"active":{"none":{}}"#

    link.list(
      "{\(idle),\"viewerModes\":{\"generation\":\"\(offer)\",\"offered\":[\"windows\"],"
        + "\"singleWindow\":{\"version\":2,\"phase\":\"offered\"}}}")
    let requestSent = Signal()
    link.didWrite = { kind in if kind == .viewerModeRequest { requestSent.fire() } }
    let started = Task {
      try await session.shareMacWindow(expectedOwner: token, focus: focus, isAppActive: { true })
    }
    await requestSent.wait()

    let asked = Signal()
    link.didWrite = { kind in if kind == .windowPicker { asked.fire() } }
    link.list(
      "{\(idle),\"viewerModes\":{\"generation\":\"\(generation)\",\"offered\":[\"windows\"],"
        + "\"singleWindow\":{\"version\":2,\"phase\":\"pending\",\"request\":\"\(offer)\","
        + "\"choices\":[{\"id\":\"\(choice)\",\"app\":\"Safari\",\"title\":\"Safari\"}]}}}")
    await asked.wait()
    let ask = try JSONSerialization.jsonObject(with: link.writes.last!.1!) as? NSDictionary
    check(
      ask == ["action": "artwork", "kind": "icon", "offer": offer, "generation": generation],
      "Artwork flow: the ask follows the choices list with the exact four keys")

    func icon(offer: String = "11111111-1111-4111-8111-111111111112",
              choice: String = "33333333-3333-4333-8333-333333333334", image: Data) -> Data {
      Data(offer.utf8) + Data(choice.utf8) + image
    }
    let iconPNG = Self.png(96, 96)!
    let arrived = Signal()
    session.onWindowArtwork = { _ in arrived.fire() }
    link.receive(MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: icon(image: iconPNG)))
    await arrived.wait()
    check(session.windowArtwork.count == 1 && session.windowArtwork[0].choiceId == choice,
      "Artwork flow: one live icon crosses")
    link.receive(
      MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: icon(offer: other, image: iconPNG)))
    check(session.windowArtwork.count == 1, "Artwork flow: a foreign offer is dropped at once")
    link.receive(
      MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: icon(choice: other, image: iconPNG)))
    check(session.windowArtwork.count == 1, "Artwork flow: an unknown choice is dropped at once")

    // One drawn row asks for its still: the ask names the row in five keys.
    let stillAsked = Signal()
    link.didWrite = { kind in if kind == .windowPicker { stillAsked.fire() } }
    session.requestWindowStill(offerId: offer, choiceId: choice)
    await stillAsked.wait()
    let stillAsk = try JSONSerialization.jsonObject(with: link.writes.last!.1!) as? NSDictionary
    check(
      stillAsk
        == [
          "action": "artwork", "kind": "still", "offer": offer, "generation": generation,
          "choice": choice,
        ],
      "Artwork flow: the still ask names its row in five keys")

    // The row's still crosses beside its icon.
    func still(
      offer: String = "11111111-1111-4111-8111-111111111112",
      choice: String = "33333333-3333-4333-8333-333333333334", image: Data
    ) -> Data {
      Data(offer.utf8) + Data(choice.utf8) + image
    }
    let stillJPEG = Self.jpeg(208, 132)!
    let stillArrived = Signal()
    session.onWindowArtwork = { _ in stillArrived.fire() }
    link.receive(
      MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: still(image: stillJPEG)))
    await stillArrived.wait()
    check(
      session.windowArtwork.count == 2
        && session.windowArtwork.contains(where: { $0.kind == "still" && $0.choiceId == choice }),
      "Artwork flow: a still crosses beside its icon")

    session.retireRouteFocus(MirrorRouteFocus(macId: "A"))
    check(session.windowArtwork.count == 2, "Artwork flow: an old screen leaving keeps the live pictures")

    let choose = Task {
      try await session.shareWindow(
        offerId: offer, choiceId: choice, expectedOwner: token, focus: focus, isAppActive: { true })
    }
    try await choose.value
    check(session.windowArtwork.isEmpty, "Artwork flow: choose clears the cache")
    link.receive(MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: icon(image: iconPNG)))
    check(session.windowArtwork.isEmpty, "Artwork flow: a late icon after choose is dropped")
    link.receive(MirrorInbound(owner: link.owner, kind: .windowArtwork, payload: still(image: stillJPEG)))
    check(session.windowArtwork.isEmpty, "Artwork flow: a late still after choose is dropped")

    await session.disconnect(expectedEpoch: link.owner)
    _ = try? await started.value
  }

  /// A real RGBA PNG of one exact size, for the bounded-decode cases.
  private static func png(_ width: Int, _ height: Int) -> Data? {
    let space = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage()
    else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }

  /// A real RGB JPEG of one exact size, for the bounded still-decode cases.
  private static func jpeg(_ width: Int, _ height: Int) -> Data? {
    let space = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage()
    else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }

  /// The screen a session runs on can change without a pane resize (Stage
  /// Manager moves its window to another display): the Mac is re-asked at the
  /// new screen's rate, never the old one's (#209).
  private static func screenRateChange() async throws {
    let (session, _, link) = try await connected()
    func body() -> NSDictionary {
      try! JSONSerialization.jsonObject(with: link.writes.last!.1!) as! NSDictionary
    }
    _ = try await runShare(session, on: link)

    let slower = Signal()
    link.didWrite = { kind in if kind == .viewport { slower.fire() } }
    session.paneDidChange(size, displayFPS: 60, localCursor: true)
    await slower.wait()
    check(body()["fps"] as? Int == 60, "A 60 Hz screen asks for 60")

    let faster = Signal()
    link.didWrite = { kind in if kind == .viewport { faster.fire() } }
    session.displayFPSDidChange(120)
    await faster.wait()
    check(body()["fps"] as? Int == 120, "The same window on a 120 Hz screen re-asks at 120")

    let back = Signal()
    link.didWrite = { kind in if kind == .viewport { back.fire() } }
    session.displayFPSDidChange(60)
    await back.wait()
    check(body()["fps"] as? Int == 60, "Moving back re-asks at 60")
    await session.disconnect()
  }

  /// Our own desktop switch: the pending list suspends the lease instead of
  /// ending it, and the Mac's renewed scope waits for a new frame before
  /// input returns.
  private static func spaceSwitch() async throws {
    let (session, _, link) = try await connected()
    let focus = MirrorRouteFocus(macId: "A")
    session.registerControlFocus(focus)
    session.viewCallbackOwner = UUID()
    session.canPresentControl = { true }
    check(session.installAdmissionSource { 3 }, "Sequence 3 is the next decoder admission")
    func body() -> NSDictionary {
      try! JSONSerialization.jsonObject(with: link.writes.last!.1!) as! NSDictionary
    }

    let grant = try await runShare(session, on: link)
    link.list(offer(2, consent: "offered", spaces: true))
    let owner = session.ownerToken!
    let revision = session.sources.controlRevision!
    try await session.requestControl(
      owner: owner, focus: focus, revision: revision, isAppActive: { true })
    link.list(offer(3, consent: "pending"))
    link.list(offer(4, control: true, spaces: true))
    session.surfaceAccepted(grant, sequence: 2, size: size)
    session.surfaceAccepted(grant, sequence: 3, size: size)
    check(session.controlInputArmed, "A post-grant frame arms input")
    check(session.sources.canSelectSpaces, "A marked offer under a live lease is selectable")
    check(session.sources.switchingSpace == nil, "Nothing is switching yet")
    // The person chose Touchpad; the switch must hold it on this revision.
    _ = try session.setInputMode(
      owner: owner, focus: focus, mode: "touchpad",
      revision: session.sources.controlRevision!)
    check(session.inputMode == .touchpad, "Touchpad is on")
    let ownership = session.sources.spacesOwnership!
    let spaceRevision = session.sources.spaces!.revision

    // One switch, stamped with the live scope and only the Mac's fields.
    let wrote = Signal()
    link.didWrite = { kind in if kind == .trackpadGesture { wrote.fire() } }
    let admission = try session.selectSpace(
      owner: owner, focus: focus, ownership: ownership, revision: spaceRevision, space: "3")
    check(admission == "sent", "One switch is admitted")
    await wrote.wait()
    check(
      link.writes.last?.0 == .trackpadGesture && body()["gesture"] as? String == "selectSpace"
        && body()["space"] as? String == "3"
        && body()["spaceRevision"] as? String == spaceRevision
        && body()["scopedWindowSwitch"] as? String == controlScope,
      "The switch carries the live scope and only the Mac's fields")
    // A second tap is refused while it runs.
    check(
      try session.selectSpace(
        owner: owner, focus: focus, ownership: ownership, revision: spaceRevision, space: "1")
        == "unavailable",
      "A second switch is refused, never queued")

    // The Mac starts: pending with the same R, no scope, input paused. Its
    // list has no desktops (Mission Control can do that): the last offer stays.
    link.list(offer(5, consent: "pending", inputPaused: true))
    check(session.sources.controlState == "pending", "A running switch is pending, never ended")
    check(session.sources.spaces?.ids == ["1", "2", "3"], "The last offer outlives an empty list")
    check(session.sources.switchingSpace == "3", "The row marks the desktop it is leaving for")
    check(!session.controlInputArmed, "No input during the switch")
    check(session.inputMode == .directTouch, "Input off is Direct Touch on the wire")
    check(session.sources.spacesOwnership == ownership, "The attachment stays for the row")
    // Control Center opens over the switch: the remembered Touchpad survives it.
    session.pauseControlForPictureLoss(owner: session.ownerEpoch)

    // The Mac renews with a fresh scope: no input until the new desktop frame.
    let renewedScope = "99999999-9999-4999-8999-999999999999"
    link.list(offer(6, control: true, scope: renewedScope, spaces: true))
    check(session.sources.controlState == "pending", "A renewed grant waits for its frame")
    check(!session.controlInputArmed, "No input before the new desktop is drawn")
    check(session.resumeControlAfterPictureLoss(owner: session.ownerEpoch, grant: grant), "The app is back")
    check(!session.controlInputArmed, "Being back arms nothing before the frame")
    check(session.sources.switchingSpace == "3", "The mark stays until the new desktop is drawn")
    check(session.sources.spacesOwnership != ownership, "A renewed grant is a new attachment")
    session.surfaceAccepted(grant, sequence: 4, size: size)
    check(session.controlInputArmed, "A frame after the renewal gives input back")
    check(session.sources.switchingSpace == nil, "The mark clears on the frame")
    check(session.inputMode == .touchpad, "The same revision restores Touchpad")
    check(session.sources.canSelectSpaces, "The renewed offer is selectable again")

    // A renewal the phone can't accept (a scope it already used) closes the
    // link, so the Mac does not keep a grant nobody holds.
    let again = Signal()
    link.didWrite = { kind in if kind == .trackpadGesture { again.fire() } }
    _ = try session.selectSpace(
      owner: owner, focus: focus, ownership: session.sources.spacesOwnership!,
      revision: session.sources.spaces!.revision, space: "1")
    await again.wait()
    link.list(offer(7, consent: "pending", inputPaused: true))
    link.list(offer(8, control: true, scope: controlScope, spaces: true))
    // The close is published after the link finishes closing: give that
    // teardown its turns, bounded so a missing close fails instead of hanging.
    await drainClose(session)
    check(isClosed(session.connection), "A rejected renewal closes the link")
    check(!session.controlInputArmed, "and gives no input")
    await session.disconnect()
  }

  static func main() async throws {
    HomeRouteGate.shared.setInstalled(true)
    defer { HomeRouteGate.shared.setInstalled(false) }
    try windowArtwork()
    try await windowArtworkFlow()
    try await streamChoices()
    try await screenRateChange()
    try await spaceSwitch()
    try await pacedText()
    try await keyboardOwnerRule()
    try await retiredChoices()
    try await retryRows()
    try await fastReturnRows()
    try await viewOnlyAdmission()
    try await screenGrantIdentity()
    try await viewOnlyRefusal()
    try await mainPath()
    try await failurePath()
    print("OWNED LINK PROBE: \(assertions) assertions passed in main and failure cases")
  }
}
