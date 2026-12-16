import Foundation

// Offline probe for the locked-host catalog: the Mac's own list is the only
// source of a lock reason, and only a paired Home route is told it.

@MainActor
private final class LockSignal {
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
private final class ClosedSignal {
  private(set) var reason: String?
  private(set) var willRetry: Bool?
  private var waiter: CheckedContinuation<Void, Never>?

  func observe(_ connection: MirrorSession.Connection) {
    guard case let .closed(_, reason, _, willRetry) = connection else { return }
    self.reason = reason
    self.willRetry = willRetry
    waiter?.resume()
    waiter = nil
  }

  func wait() async {
    if reason == nil { await withCheckedContinuation { waiter = $0 } }
  }
}

@MainActor
private final class LockLink: MirrorLink {
  let closing = LockSignal()
  let owner: Int
  let receive: (MirrorInbound) -> Void
  var closes = 0

  init(owner: Int, receive: @escaping (MirrorInbound) -> Void) {
    self.owner = owner
    self.receive = receive
  }

  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws {
    guard commit({}) else { throw MirrorLiveTransportError.unauthorized }
  }

  func list(_ json: String) {
    receive(MirrorInbound(owner: owner, kind: .windowList, payload: Data(json.utf8)))
  }

  func close() async {
    closing.fire()
    closes += 1
  }
}

@MainActor
private final class LockTransport: MirrorTransport {
  var links: [LockLink] = []

  func open(
    macId: String, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    let link = LockLink(owner: owner, receive: onMessage)
    links.append(link)
    return link
  }
}

@main
@MainActor
struct MirrorLockedHostProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  /// A Mac that says `locked` in its own catalog keeps that exact reason on a
  /// paired Home route, instead of the generic refusal.
  private static func lockedHomeRouteKeepsItsReason() async throws {
    for (offConsole, expected) in [(false, "macLocked"), (true, "macSessionUnavailable")] {
      let session = MirrorSession(viewOnly: true)
      let transport = LockTransport()
      session.transport = transport
      let token = try session.prepareRoute(macId: "A")
      _ = try await session.connectRoute(macId: "A", attempt: token)
      let link = transport.links[0]
      let closed = ClosedSignal()
      session.onConnection = { closed.observe($0) }
      let flag = offConsole ? #","offConsole":true"# : ""
      link.list(#"{"macName":"Fixture","windows":[],"locked":true\#(flag)}"#)
      await closed.wait()
      check(closed.reason == expected, "An explicit locked catalog keeps \(expected)")
      check(closed.willRetry == false, "A lock never retries by itself")
      check(session.ownerToken == nil && !session.sources.screenOffered,
        "A lock retires the route and its offer")
    }
  }

  /// No route, no lock detail: the same catalog keeps the generic reason.
  private static func lockedCatalogWithoutARouteStaysGeneric() async throws {
    let session = MirrorSession(viewOnly: true)
    let transport = LockTransport()
    session.transport = transport
    let closed = ClosedSignal()
    session.onConnection = { closed.observe($0) }
    _ = try await session.connect(macId: "A", macName: "A")
    transport.links[0].list(#"{"macName":"Fixture","windows":[],"locked":true}"#)
    await closed.wait()
    check(closed.reason == "refused", "A paired-less route is never told the lock")
    check(closed.reason != "macLocked" && closed.reason != "macSessionUnavailable",
      "No lock literal leaks without a paired Home route")
  }

  /// A generic empty catalog is not a lock: never infer one from an error.
  private static func genericEmptyCatalogStaysGeneric() async throws {
    let session = MirrorSession(viewOnly: true)
    let transport = LockTransport()
    session.transport = transport
    let token = try session.prepareRoute(macId: "A")
    _ = try await session.connectRoute(macId: "A", attempt: token)
    let closed = ClosedSignal()
    session.onConnection = { closed.observe($0) }
    transport.links[0].list(#"{"macName":"Fixture","windows":[]}"#)
    await closed.wait()
    check(closed.reason == "refused", "An empty catalog without a lock bit stays generic")
  }

  private static func run(_ label: String, _ body: @MainActor () async throws -> Void) async throws {
    let watchdog = Task.detached {
      do { try await Task.sleep(for: .seconds(12)) } catch { return }
      FileHandle.standardError.write(Data("Locked host probe timed out in \(label)\n".utf8))
      exit(2)
    }
    defer { watchdog.cancel() }
    try await body()
  }

  static func main() async throws {
    try await run("locked Home route", lockedHomeRouteKeepsItsReason)
    try await run("no route", lockedCatalogWithoutARouteStaysGeneric)
    try await run("generic empty catalog", genericEmptyCatalogStaysGeneric)
    print("LOCKED HOST PROBE: \(assertions) assertions passed")
  }
}
