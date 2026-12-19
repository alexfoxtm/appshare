import Darwin
import Foundation
import Network
import os

private enum ProbeError: Error { case socket, unexpectedSuccess }

private final class Peer: @unchecked Sendable {
  private let listening: Int32
  let port: UInt16
  private var remote: Int32 = -1

  init(window: Int32? = nil) throws {
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    guard listener >= 0 else { throw ProbeError.socket }
    var transferred = false
    defer { if !transferred { Darwin.close(listener) } }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    if var window {
      guard setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &window, socklen_t(MemoryLayout<Int32>.size)) == 0
      else { throw ProbeError.socket }
    }
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) }
    }
    guard bound == 0, listen(listener, 1) == 0 else { throw ProbeError.socket }
    let named = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &size) }
    }
    guard named == 0 else { throw ProbeError.socket }
    port = UInt16(bigEndian: address.sin_port)
    listening = listener
    transferred = true
  }

  deinit {
    if remote >= 0 { Darwin.close(remote) }
    Darwin.close(listening)
  }

  @MainActor
  func dial() async throws -> NWConnection {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    let connection = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
      using: NWParameters(tls: nil, tcp: tcp))
    let states = AsyncStream<NWConnection.State>.makeStream()
    connection.stateUpdateHandler = { states.continuation.yield($0) }
    connection.start(queue: DispatchQueue(label: "Mirror loopback probe"))
    for await state in states.stream {
      switch state {
      case .ready:
        connection.stateUpdateHandler = nil
        states.continuation.finish()
        remote = accept(listening, nil, nil)
        var timeout = timeval(tv_sec: 4, tv_usec: 0)
        guard remote >= 0,
          setsockopt(remote, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { connection.forceCancel(); throw ProbeError.socket }
        return connection
      case .failed(let error):
        connection.forceCancel()
        throw error
      default: break
      }
    }
    connection.forceCancel()
    throw CancellationError()
  }

  func send(_ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let count = Darwin.send(remote, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
        guard count > 0 else { throw ProbeError.socket }
        offset += count
      }
    }
  }

  func read() throws -> (UInt8, [UInt8]) {
    let bytes = try readExact(14)
    let length = bytes[10..<14].reduce(0) { ($0 << 8) | Int($1) }
    return (bytes[0], try readExact(length))
  }

  private func readExact(_ count: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    try bytes.withUnsafeMutableBytes { buffer in
      var offset = 0
      while offset < count {
        let read = Darwin.recv(remote, buffer.baseAddress!.advanced(by: offset), count - offset, 0)
        guard read > 0 else { throw ProbeError.socket }
        offset += read
      }
    }
    return bytes
  }

  func finishSending() { _ = shutdown(remote, SHUT_WR) }

  func expectClosed() throws {
    var byte: UInt8 = 0
    let count = recv(remote, &byte, 1, 0)
    guard count == 0 || (count < 0 && errno == ECONNRESET) else { throw ProbeError.socket }
  }
}

@main
@MainActor
private struct MirrorLiveTransportProbe {
  private enum Event {
    case message(MirrorInbound), picture(MirrorLivePicture), closed
  }

  private final class LateGate {
    var ready: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { ready = $0 } }
    func release() { ready?.resume(); ready = nil }
  }

  static func main() async throws {
    try await helloAndIngress()
    for (reason, closed) in [("windowClosed", true), ("futureReason", false)] {
      let peer = try Peer()
      let events = AsyncStream<MirrorGoodbye>.makeStream()
      var next = events.stream.makeAsyncIterator()
      let link = try await transport(peer).open(macId: "paired", owner: 7,
        onMessage: { _ in preconditionFailure("goodbye delivered as content") },
        onClose: { events.continuation.yield($0) })
      try checkHello(peer)
      let payload = Array(#"{"reason":"\#(reason)","message":"fixture","reconnect":true}"#.utf8)
      try peer.send(header(22, 0, UInt32(payload.count)) + payload)
      guard let notice = await next.next() else { preconditionFailure("missing goodbye") }
      precondition(notice.windowClosed == closed && notice.mayReconnect == !closed)
      precondition(notice.message == "fixture" && !notice.transportLost)
      precondition(notice.hostReason == reason)
      await link.close()
    }
    // The Mac's own reason reaches the close table the same way it reaches the wire.
    let reasons: [(String, String?)] = [
      ("quit", "macQuit"), ("sleep", "macSleeping"), ("restarting", "macRestarting"),
      ("busy", "busy"), ("pairingRequired", "pairingRequired"), ("update", "updateRequired"),
      ("removed", "removed"), ("windowClosed", "windowClosed"),
      ("remoteOff", "remoteAccessOff"), ("internetOff", "remoteAccessOff"), ("futureReason", nil),
    ]
    for (reason, closeReason) in reasons {
      let peer = try Peer()
      let events = AsyncStream<MirrorGoodbye>.makeStream()
      var next = events.stream.makeAsyncIterator()
      let link = try await transport(peer).open(macId: "paired", owner: 7,
        onMessage: { _ in preconditionFailure("goodbye delivered as content") },
        onClose: { events.continuation.yield($0) })
      try checkHello(peer)
      let payload = Array(#"{"reason":"\#(reason)"}"#.utf8)
      try peer.send(header(22, 0, UInt32(payload.count)) + payload)
      guard let notice = await next.next() else { preconditionFailure("missing goodbye") }
      precondition(notice.closeReason == closeReason, "\(reason) maps to \(String(describing: notice.closeReason))")
      await link.close()
    }
    print("PASS hello-first, partial header/payload, ordered immutable owner/grant, keyframe flag")
    try await failures()
    print("PASS EOF and caps, real write backpressure, revocation, exact close, late dial cleanup")
  }

  private static func transport(
    _ peer: Peer, writeTimeout: Duration = .seconds(2), pictureSink: MirrorLivePictureSink? = nil
  ) -> MirrorLiveTransport {
    MirrorLiveTransport(dial: { id, _, deadline, isCurrent in
      precondition(id == "paired" && ContinuousClock.now < deadline && isCurrent())
      let connection = try await peer.dial()
      return MirrorAuthenticatedConnection(connection: connection, close: { connection.forceCancel() })
    }, hello: MirrorNegotiatedHello(appVersion: "0.7", protocolVersion: 1),
      pictureSink: pictureSink, writeTimeout: writeTimeout)
  }

  private static func checkHello(_ peer: Peer) throws {
    let (kind, payload) = try peer.read()
    let hello = try JSONSerialization.jsonObject(with: Data(payload)) as? [String: Any]
    precondition(kind == 23 && hello?["appVersion"] as? String == "0.7")
    precondition(hello?["protocol"] as? Int == 1 && hello?["viewerModes"] as? Int == 1)
    precondition(hello?["mirrorAutomaticControl"] == nil)
  }

  private static func header(_ kind: UInt8, _ flag: UInt8, _ length: UInt32) -> [UInt8] {
    [kind] + Array(repeating: 0, count: 8) + [flag] + (0..<4).map {
      UInt8(truncatingIfNeeded: length >> ((3 - $0) * 8))
    }
  }

  private static func helloAndIngress() async throws {
    let peer = try Peer()
    let events = AsyncStream<Event>.makeStream()
    let resolutions = AsyncStream<Void>.makeStream()
    var nextEvent = events.stream.makeAsyncIterator()
    var nextResolution = resolutions.stream.makeAsyncIterator()
    let first = MirrorSession.PictureGrant(owner: 17, generation: 1, scope: "first")
    let next = MirrorSession.PictureGrant(owner: 17, generation: 2, scope: "next")
    var current: MirrorSession.PictureGrant?
    let link = try await transport(peer, pictureSink: MirrorLivePictureSink(grant: { owner in
      precondition(owner == 17)
      if current != nil { resolutions.continuation.yield(()) }
      return current
    }, accept: { events.continuation.yield(.picture($0)) })).open(
      macId: "paired", owner: 17,
      onMessage: { events.continuation.yield(.message($0)) },
      onClose: { _ in preconditionFailure("explicit close must suppress onClose") })
    try checkHello(peer)

    // Kind 225 is the Mac's text focus.
    let focus = Data(
      #"{"type":"textInputFocus","editable":true,"frame":{"x":1,"y":2,"width":3,"height":4}}"#.utf8)
    try peer.send(header(225, 0, UInt32(focus.count)) + focus)
    guard case let .message(focusInbound) = await nextEvent.next()
    else { preconditionFailure("missing focus") }
    precondition(focusInbound.kind == .textInputFocus && focusInbound.payload == focus)

    // A kind this build's enum does not know still reaches the focus lane
    // when the message names itself; other unknown traffic stays dropped.
    // 254 is not named by the contract, unlike 226 (the shared window's wait).
    let unnamed: UInt8 = 254
    let pad = Array(#"{"pad""#.utf8)
    try peer.send(header(unnamed, 0, UInt32(focus.count)) + focus)
    try peer.send(header(unnamed, 0, UInt32(pad.count)) + pad)
    // The dedicated links' kinds are never read as focus on this link, even
    // when their payload looks exactly like it.
    try peer.send(header(209, 0, UInt32(focus.count)) + focus)
    try peer.send(header(210, 0, UInt32(focus.count)) + focus)
    try peer.send(header(2, 0, 1) + [7])
    guard case let .message(shapeInbound) = await nextEvent.next()
    else { preconditionFailure("missing shape focus") }
    precondition(shapeInbound.kind == .scopedFieldFocus && shapeInbound.payload == focus)
    guard case let .message(nextList) = await nextEvent.next() else { preconditionFailure("missing list") }
    precondition(nextList.kind == .windowList && nextList.payload == Data([7]))

    let firstHeader = header(1, 0, 3)
    try peer.send(header(13, 0, 0) + header(0, 0, 1) + [8] + header(2, 0, 1) + [9]
      + Array(firstHeader.prefix(5)))
    guard case let .message(list) = await nextEvent.next() else { preconditionFailure("missing list") }
    precondition(list.kind == .windowList && list.owner == 17 && list.payload == Data([9]))

    current = first
    try peer.send(Array(firstHeader.dropFirst(5)))
    _ = await nextResolution.next()
    current = next
    try peer.send([0, 0])
    try peer.send([1] + header(1, 1, 2) + [4, 5])
    guard case let .picture(a) = await nextEvent.next(),
      case let .picture(b) = await nextEvent.next()
    else { preconditionFailure("missing frames") }
    precondition(a.grant == first && a.inbound.owner == 17 && !a.inbound.isKeyframe)
    precondition(b.grant == next && b.inbound.owner == 17 && b.inbound.isKeyframe)
    precondition(a.inbound.payload == Data([0, 0, 1]) && b.inbound.payload == Data([4, 5]))

    try await mustFail { try await link.send(kind: .hello, payload: nil) { preconditionFailure("second hello") } }
    try await link.send(kind: .viewport, payload: Data([7])) { true }
    let written = try peer.read()
    precondition(written.0 == 9 && written.1 == [7])
    await link.close()
    await link.close()
    try peer.expectClosed()
  }

  private static func failures() async throws {
    let malformed = [
      Array(header(2, 0, 1).prefix(6)), header(2, 0, 4) + [5],
      header(2, 0, .max), header(1, 1, (32 << 20) + 1),
    ]
    for (index, bytes) in malformed.enumerated() {
      let peer = try Peer()
      let events = AsyncStream<Event>.makeStream()
      var next = events.stream.makeAsyncIterator()
      var closes = 0
      let link = try await transport(peer).open(macId: "paired", owner: 9, onMessage: { _ in
        preconditionFailure("malformed payload delivered")
      }, onClose: { _ in
        closes += 1
        events.continuation.yield(.closed)
      })
      try checkHello(peer)
      try peer.send(bytes)
      if index < 2 { peer.finishSending() }
      guard case .closed = await next.next() else { preconditionFailure("missing failure callback") }
      await link.close()
      precondition(closes == 1)
      try peer.expectClosed()
    }

    let old = try Peer(window: 4096)
    let replacement = try Peer()
    let a = try await transport(old).open(macId: "paired", owner: 1, onMessage: { _ in }, onClose: {
      _ in preconditionFailure("old socket was closed explicitly")
    })
    let b = try await transport(replacement).open(macId: "paired", owner: 2, onMessage: { _ in }, onClose: {
      _ in preconditionFailure("replacement closed early")
    })
    try checkHello(old)
    try checkHello(replacement)
    let block = Data(count: 1 << 20)
    let writing = AsyncStream<Void>.makeStream()
    var starts = writing.stream.makeAsyncIterator()
    let active = Task {
      try await a.send(kind: .viewport, payload: block) { writing.continuation.yield(()); return true }
    }
    _ = await starts.next()
    var valid = true
    var checks = 0
    let enqueue = AsyncStream<Void>.makeStream()
    var enqueued = enqueue.stream.makeAsyncIterator()
    let queued = Task {
      enqueue.continuation.yield(())
      try await a.send(kind: .viewerModeRequest, payload: Data([12])) { checks += 1; return valid }
    }
    _ = await enqueued.next()
    precondition(checks == 0, "queued write must be behind native backpressure")
    valid = false
    let full = try await Task.detached { try old.read() }.value
    precondition(full.0 == 9 && full.1.count == block.count)
    try await active.value
    try await mustFail { try await queued.value }
    precondition(checks == 1)
    try await a.send(kind: .viewport, payload: Data([15])) { true }
    let oldNext = try old.read()
    precondition(oldNext.0 == 9 && oldNext.1 == [15])

    let blocked = Task {
      try await a.send(kind: .viewport, payload: block) { writing.continuation.yield(()); return true }
    }
    _ = await starts.next()
    let retired = Task {
      enqueue.continuation.yield(())
      try await a.send(kind: .viewerModeRequest, payload: Data([13])) { preconditionFailure("retired write authorized") }
    }
    _ = await enqueued.next()
    await a.close()
    await a.close()
    try await mustFail { try await blocked.value }
    try await mustFail { try await retired.value }
    try await b.send(kind: .viewport, payload: Data([14])) { true }
    let written = try replacement.read()
    precondition(written.0 == 9 && written.1 == [14])
    await b.close()
    try replacement.expectClosed()

    let slow = try Peer(window: 4096)
    let close = AsyncStream<Void>.makeStream()
    var didClose = close.stream.makeAsyncIterator()
    let stalled = try await transport(slow, writeTimeout: .milliseconds(180)).open(
      macId: "paired", owner: 3, onMessage: { _ in }, onClose: { _ in close.continuation.yield(()) })
    try checkHello(slow)
    do {
      try await stalled.send(kind: .viewport, payload: block) { true }
      throw ProbeError.unexpectedSuccess
    } catch MirrorLiveTransportError.timeout {}
    _ = await didClose.next()

    for cancel in [false, true] {
      let peer = try Peer()
      let waiting = AsyncStream<Void>.makeStream()
      var wait = waiting.stream.makeAsyncIterator()
      let gate = LateGate()
      let closes = OSAllocatedUnfairLock(initialState: 0)
      let late = MirrorLiveTransport(dial: { _, _, _, _ in
        let connection = try await peer.dial()
        waiting.continuation.yield(())
        await gate.wait()
        return MirrorAuthenticatedConnection(connection: connection, close: {
          closes.withLock { $0 += 1 }
          connection.forceCancel()
        })
      }, hello: MirrorNegotiatedHello(), openTimeout: cancel ? .seconds(2) : .milliseconds(180))
      let open = Task {
        try await late.open(macId: "paired", owner: 5, onMessage: { _ in preconditionFailure("late message") },
          onClose: { _ in preconditionFailure("late close callback") })
      }
      _ = await wait.next()
      if cancel { open.cancel() }
      try await mustFail { _ = try await open.value }
      gate.release()
      try await Task.detached { try peer.expectClosed() }.value
      precondition(closes.withLock { $0 } == 1)
    }
  }

  private static func mustFail(_ work: () async throws -> Void) async throws {
    do { try await work() }
    catch { return }
    throw ProbeError.unexpectedSuccess
  }
}
