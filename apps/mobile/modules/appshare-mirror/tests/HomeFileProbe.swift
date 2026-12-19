import Darwin
import Foundation
import Network

/// Offline probe for the files link: the pure wire rules, the exact Hello, the
// The scripted Mac is a loopback TCP peer that frames kind 23/209 bytes exactly
// as the host does, so the real transport, the real session and the real pick
// store run against it. No Mac, device or network is involved.
private enum ProbeError: Error { case socket, unexpected, badFrame }

private final class ScriptedMac: @unchecked Sendable {
  private let listening: Int32
  private var remote: Int32 = -1
  let port: UInt16
  /// After the Hello, the phone may send only these kinds on a files link.
  var allowedKinds: Set<UInt8>?
  /// How many connections were accepted; a redial after a close is the next.
  private(set) var connectionCount = 0

  init(receiveWindow: Int32? = nil) throws {
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    guard listener >= 0 else { throw ProbeError.socket }
    var transferred = false
    defer { if !transferred { Darwin.close(listener) } }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    if var window = receiveWindow {
      guard setsockopt(
        listener, SOL_SOCKET, SO_RCVBUF, &window, socklen_t(MemoryLayout<Int32>.size)) == 0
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
    connection.start(queue: DispatchQueue(label: "Home files loopback probe"))
    for await state in states.stream {
      switch state {
      case .ready:
        connection.stateUpdateHandler = nil
        states.continuation.finish()
        // A redial after a closed link: the old peer socket is done.
        if remote >= 0 { Darwin.close(remote) }
        remote = accept(listening, nil, nil)
        guard remote >= 0 else { connection.forceCancel(); throw ProbeError.socket }
        connectionCount += 1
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

  func shutdownWrite() { _ = shutdown(remote, SHUT_WR) }

  var isConnected: Bool { remote >= 0 }

  /// Reads block the calling thread, so the probe runs them off the main
  /// actor: the session that produces the bytes needs the main actor free.
  func readFrameAsync(timeout: TimeInterval) async throws -> (kind: UInt8, payload: [UInt8])? {
    try await Task.detached(priority: .userInitiated) { try self.readFrame(timeout: timeout) }.value
  }

  func readUploadAsync(timeout: TimeInterval) async throws -> [UInt8]? {
    try await Task.detached(priority: .userInitiated) { try self.readUpload(timeout: timeout) }.value
  }

  func expectNoUploadAsync(timeout: TimeInterval) async throws {
    try await Task.detached(priority: .userInitiated) { try self.expectNoUpload(timeout: timeout) }.value
  }

  // MARK: Framing

  func send(_ kind: UInt8, _ payload: [UInt8]) throws {
    var bytes = [UInt8]()
    bytes.append(kind)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: 9))
    let length = UInt32(payload.count)
    for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: length >> ((3 - index) * 8))) }
    bytes.append(contentsOf: payload)
    try sendBytes(bytes)
  }

  func sendJSON(_ kind: UInt8, _ object: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try send(kind, [UInt8](data))
  }

  /// An upload reply: the op byte then the JSON, as `UploadWire` frames them.
  func sendUpload(_ op: UInt8, _ object: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try send(209, [op] + [UInt8](data))
  }

  private func sendBytes(_ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let count = Darwin.send(remote, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
        guard count > 0 else { throw ProbeError.socket }
        offset += count
      }
    }
  }

  /// One whole frame, or nil when nothing arrived before the timeout.
  func readFrame(timeout: TimeInterval) throws -> (kind: UInt8, payload: [UInt8])? {
    var value = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
    guard setsockopt(
      remote, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size)) == 0
    else { throw ProbeError.socket }
    guard let header = try readExact(14, allowEmptyTimeout: true) else { return nil }
    let length = header[10..<14].reduce(0) { ($0 << 8) | Int($1) }
    if let allowedKinds, !allowedKinds.contains(header[0]) {
      throw ProbeError.unexpected
    }
    guard let payload = try readExact(length, allowEmptyTimeout: false) else {
      throw ProbeError.badFrame
    }
    return (header[0], payload)
  }

  private func readExact(_ count: Int, allowEmptyTimeout: Bool) throws -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
      let got = bytes.withUnsafeMutableBytes {
        Darwin.recv(remote, $0.baseAddress!.advanced(by: offset), count - offset, 0)
      }
      if got == 0 { throw ProbeError.socket }
      if got < 0 {
        if errno == EAGAIN || errno == EWOULDBLOCK {
          if offset == 0 && allowEmptyTimeout { return nil }
          throw ProbeError.socket
        }
        throw ProbeError.socket
      }
      offset += got
    }
    return bytes
  }

  /// Reads past pings and pongs until a kind 209 frame arrives, or nil.
  func readUpload(timeout: TimeInterval) throws -> [UInt8]? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      guard let frame = try readFrame(timeout: max(0.01, deadline.timeIntervalSinceNow))
      else { return nil }
      if frame.kind == 209 { return frame.payload }
    }
    return nil
  }

  func expectNoUpload(timeout: TimeInterval) throws {
    if try readUpload(timeout: timeout) != nil {
      throw ProbeError.unexpected
    }
  }
}

private struct UploadFrame {
  enum Op: UInt8 { case offer = 13, accept, chunk, ack, complete, cancel }
  let op: Op
  let id: String
  let offset: UInt64
  let data: [UInt8]
  let json: [String: Any]?

  init?(_ payload: [UInt8]) {
    guard let first = payload.first, let op = Op(rawValue: first) else { return nil }
    self.op = op
    if op == .chunk {
      guard payload.count > 45,
        let id = String(bytes: payload[1..<37], encoding: .ascii)
      else { return nil }
      self.id = id
      var offset: UInt64 = 0
      for index in 37..<45 { offset = offset << 8 | UInt64(payload[index]) }
      self.offset = offset
      data = Array(payload[45...])
      json = nil
    } else {
      id = ""
      offset = 0
      data = []
      json = (try? JSONSerialization.jsonObject(with: Data(payload.dropFirst()))) as? [String: Any]
    }
  }
}

private final class Recorder {
  var snapshots: [HomeFilesSnapshot] = []
  var last: HomeFilesSnapshot? { snapshots.last }
}

/// A reference box, so a probe can share a value with a hook.
private final class Box<T>: @unchecked Sendable {
  var v: T
  init(_ v: T) { self.v = v }
}

/// A kept assertion that failed: collected so one run reports every fault.
private struct ProbeFault: Error, CustomStringConvertible {
  let description: String
}

@main
@MainActor
private struct HomeFileProbe {
  static func main() async throws {
    setvbuf(stdout, nil, _IONBF, 0)
    let only = CommandLine.arguments.dropFirst().first
    var faults: [String] = []
    func keep(_ name: String, _ body: () async throws -> Void) async {
      if let only, !name.hasPrefix(only) { return }
      do {
        try await body()
        print("PASS \(name)")
      } catch {
        print("FAULT \(name): \(error)")
        faults.append(name)
      }
    }
    try wireRules()
    print("PASS wire rules: exact Hello, names, offers, chunks, receipts, sender window, link watch")
    try pickCapSplit()
    print("PASS a pick past the 50-file cap is counted as refused, never dropped")
    try macRefusalWords()
    print("PASS Mac refusal reasons map to words the screen has, never their codes")
    try await exactHelloAndNoEarlySend()
    print("PASS exact Hello and nothing but transport control before the answer")
    try await olderMacWithoutAnswer()
    print("PASS older Mac without filesOnly answer is outdated and never offered")
    try await lateGrantWins()
    print("PASS late grant wins over the not-allowed hint")
    try await windowOfOneAndFour()
    print("PASS window of one piece and of four obeyed")
    try await grantLostMidFile()
    print("PASS grant lost in mid-file stops at once")
    try await fileChangedBetweenReads()
    print("PASS file changed between the two reads fails that item")
    try await zeroBytes()
    print("PASS zero bytes: offer only, receipt saves it")
    try await tooLarge()
    print("PASS 2 GiB + 1 refused before hashing")
    try await receiptLost()
    print("PASS receipt lost after the last piece: unconfirmed, no resend")
    try await stopWhileWriteBlocked()
    print("PASS stop while a write is blocked")
    try await duplicatesAndRestart()
    print("PASS a doubled id is sent once; Stop then Send keeps the new batch")
    try await reopenAfterFailedConnect()
    print("PASS Try Again after a failed connect dials again")
    try await lateHelloDialAgain()
    print("PASS a closed files link redials with a fresh Hello")
    try await closeDeletesOnlyOurCopies()
    print("PASS close deletes exactly our copies")
    try mirrorAndTerminalHellos()
    print("PASS Mirror and Terminal Hellos byte-for-byte unchanged")
    await keep("f01-stop-after-last-piece-unconfirmed", stopAfterLastPiece)
    await keep("f02-receipt-during-piece-write", receiptDuringPieceWrite)
    await keep("f03-send-remaining-redials", sendRemainingRedials)
    await keep("f04-close-during-copy", closeDuringCopy)
    await keep("f05-photo-name-keeps-extension", photoNameKeepsExtension)
    await keep("f06-inactive-is-not-background", inactiveIsNotBackground)
    await keep("f07-idle-timer-only-while-sending", idleTimerOnlyWhileSending)
    await keep("f08-link-lost-while-hashing", linkLostWhileHashing)
    await keep("f09-link-lost-in-retry-wait", linkLostInRetryWait)
    await keep("f10-socket-closed-after-authority-ends", socketClosedAfterAuthorityEnds)
    await keep("f11-old-socket-cannot-end-new-link", oldSocketCannotEndNewLink)
    await keep("f12-stop-stops-queued-send", stopStopsQueuedSend)
    await keep("f13-stop-then-send-in-gap", stopThenSendInGap)
    await keep("f14-empty-file-without-receipt", emptyFileWithoutReceipt)
    await keep("f15-adopt-after-close", adoptAfterClose)
    await keep("f16-old-copies-swept-at-start", oldCopiesSweptAtStart)
    await keep("f17-remove-after-failed-connect", removeAfterFailedConnect)
    await keep("f18-send-after-admission-ends", sendAfterAdmissionEnds)
    await keep("f19-failed-dial-clears-queue", failedDialClearsQueue)
    await keep("f20-lock-in-offer-gap-stops", lockInOfferGapStops)
    await keep("f21-stop-after-receipt-keeps-sent", stopAfterReceiptKeepsSent)
    await keep("f22-slow-next-file-has-no-gap", nextFileReadAhead)
    await keep("f23-timeout-does-not-carry", timedOutDoesNotCarry)
    await keep("f24-small-before-large-read-ahead", smallBeforeLargeReadAhead)
    await keep("f25-background-reason-kept", backgroundReasonKept)
    await keep("f26-refused-renew-keeps-queue-clean", refusedRenewKeepsQueueClean)
    await keep("f27-queued-tap-while-locked-stops", queuedTapWhileLockedStops)
    await keep("f28-stop-during-prepare-ends-fast", stopDuringPrepareEndsFast)
    await keep("f29-background-after-link-end-kept", backgroundAfterLinkEndKept)
    await keep("f30-rate-limited-ends-with-its-own-stop", rateLimitedEndsWithItsOwnStop)
    if !faults.isEmpty { throw ProbeError.unexpected }
  }

  // MARK: - Pure wire rules

  static let expectedHello =
    #"{"appVersion":"0.7.0","build":"364","device":"iPhone","fileSend":1,"filesOnly":1,"protocol":1,"uploadGrantBinding":1}"#

  static func wireRules() throws {
    let hello = HomeFilesHello(appVersion: "0.7.0", build: "364", device: "iPhone")
    let encoded = try hello.encoded()
    precondition(String(decoding: encoded, as: UTF8.self) == expectedHello)
    let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
    precondition(Set(object.keys) == HomeFilesHello.fieldNames)
    precondition(HomeFilesHello.fieldNames.count == 7)
    precondition(object["fileSend"] as? Int == 1 && object["filesOnly"] as? Int == 1)
    precondition(object["uploadGrantBinding"] as? Int == 1 && object["protocol"] as? Int == 1)

    // Names: the Mac's clean, then idempotent.
    for (raw, cleaned) in [
      ("a:b/c\\d.txt", "a-b-c-d.txt"),
      (".hidden", "File.hidden"),
      ("", "File"),
      ("x\u{202E}y", "xy"),
      ("trail... ", "trail"),
      ("dot.", "dot"),
    ] {
      precondition(HomeFilesWire.clean(raw) == cleaned, "\(raw)")
      precondition(HomeFilesWire.clean(cleaned) == cleaned)
    }
    precondition(HomeFilesWire.validName("clip.mov"))
    precondition(!HomeFilesWire.validName(".hidden"))
    precondition(!HomeFilesWire.validName("a:b"))
    precondition(!HomeFilesWire.validName("a/b"))

    let token = "01234567-89ab-cdef-0123-456789abcdef"
    let digest = String(repeating: "ab", count: 32)
    let grant = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let offer = HomeFilesOffer(
      id: token, name: "clip.mov", size: 10, sha256: digest, mimeType: "video/quicktime",
      uploadGrant: grant)
    precondition(offer.isValid)
    precondition(HomeFilesOutbound.offer(offer).encoded() != nil)
    precondition(HomeFilesOutbound.offer(
      HomeFilesOffer(id: token.uppercased(), name: "clip.mov", size: 10, sha256: digest,
        mimeType: nil, uploadGrant: grant)).encoded() == nil)
    precondition(!HomeFilesOffer(
      id: token, name: "clip.mov", size: HomeFilesLimits.maxFileSize + 1, sha256: digest,
      mimeType: nil, uploadGrant: grant).isValid)
    precondition(!HomeFilesOffer(
      id: token, name: "clip.mov", size: 10, sha256: digest.uppercased(), mimeType: nil,
      uploadGrant: grant).isValid)
    precondition(!HomeFilesOffer(
      id: token, name: "clip.mov", size: 10, sha256: digest, mimeType: "Video/QuickTime",
      uploadGrant: grant).isValid)

    // A chunk is op, id, big-endian offset, bytes.
    let chunk = HomeFilesChunk(id: token, offset: 0x0102_03, data: Data([9, 8]))
    let chunkBytes = HomeFilesOutbound.chunk(chunk).encoded() ?? Data()
    precondition(chunkBytes.count == 45 + 2)
    precondition([UInt8](chunkBytes[37..<45]) == [0, 0, 0, 0, 0, 1, 2, 3])
    precondition(!HomeFilesChunk(id: token, offset: 0, data: Data()).isValid)
    precondition(!HomeFilesChunk(
      id: token, offset: HomeFilesLimits.maxFileSize, data: Data([1])).isValid)

    // Host replies validate before they are trusted.
    func inbound(_ object: [String: Any], op: UInt8) -> HomeFilesInbound? {
      var bytes = [op]
      bytes.append(contentsOf: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
      return HomeFilesInbound.parse(Data(bytes))
    }
    precondition(inbound(["id": token, "window": 65536], op: 14) != nil)
    precondition(inbound(["id": token, "window": 0], op: 14) == nil)
    precondition(inbound(["id": token, "received": 65536], op: 16) != nil)
    precondition(inbound(["id": token, "received": HomeFilesLimits.maxFileSize + 1], op: 16) == nil)
    let receipt = ["id": token, "verified": true, "savedFolder": "/Users/me/Downloads/AppShare",
                   "savedName": "clip.mov"] as [String: Any]
    precondition(inbound(receipt, op: 17) != nil)
    precondition(inbound(["id": token, "verified": true, "savedFolder": "/Users/../x",
                          "savedName": "clip.mov"], op: 17) == nil)
    precondition(inbound(["id": token, "reason": "busy"], op: 18) != nil)
    precondition(inbound(["id": token, "reason": "has space"], op: 18) == nil)

    // The sender never puts more in flight than the granted window.
    var sender = HomeFilesSender(offer: offer, now: 0)!
    precondition(sender.onAccept(HomeFilesAccept(id: token, window: 65536), now: 0))
    precondition(sender.nextChunkRange() == 0..<10)
    precondition(sender.noteChunkSent(endOffset: 10, now: 0))
    precondition(sender.nextChunkRange() == nil)
    precondition(!sender.onAck(HomeFilesAck(id: token, received: 11), now: 0))
    precondition(sender.onAck(HomeFilesAck(id: token, received: 10), now: 0))

    // The link watch: hint, late grant, lock, older Mac.
    var watch = HomeFilesLinkWatch()
    let plain = HomeFilesList(locked: false, hostFileReceive: 1, filesOnly: 1)
    precondition(watch.observe(plain, at: 0, notAllowedHint: 2, supportDeadline: 3) == .waiting)
    precondition(watch.observe(plain, at: 2.5, notAllowedHint: 2, supportDeadline: 3) == .notAllowed)
    let granted = HomeFilesList(
      locked: false, hostFileReceive: 1, uploadGrant: grant.uuidString, filesOnly: 1)
    precondition(watch.observe(granted, at: 4, notAllowedHint: 2, supportDeadline: 3) == .ready(grant))
    let locked = HomeFilesList(locked: true, filesOnly: 1)
    precondition(watch.observe(locked, at: 5, notAllowedHint: 2, supportDeadline: 3) == .grantLost)
    var older = HomeFilesLinkWatch()
    let legacy = HomeFilesList(locked: false, hostFileReceive: 1)
    precondition(older.observe(legacy, at: 0, notAllowedHint: 2, supportDeadline: 3) == .waiting)
    precondition(older.observe(legacy, at: 3.5, notAllowedHint: 2, supportDeadline: 3) == .outdated)
  }

  // MARK: - Pick cap

  /// The document picker ignores its selection limit: everything past the room
  /// left is counted as refused so the screen can say it, never dropped.
  static func pickCapSplit() throws {
    precondition(
      HomeFilesPickFit.of(count: 60, limit: 50) == HomeFilesPickFit(accepted: 50, trimmed: 10))
    precondition(
      HomeFilesPickFit.of(count: 3, limit: 50) == HomeFilesPickFit(accepted: 3, trimmed: 0))
    precondition(
      HomeFilesPickFit.of(count: 3, limit: 0) == HomeFilesPickFit(accepted: 0, trimmed: 3))
    precondition(
      HomeFilesPickFit.of(count: 0, limit: 50) == HomeFilesPickFit(accepted: 0, trimmed: 0))
  }

  // MARK: - Mac refusal words

  /// Every reason the Mac can send for an upload has an outcome the screen has
  /// words for; an unknown one lands on the plain fallback, never its code.
  static func macRefusalWords() throws {
    let expected: [(reason: String, effect: HomeFilesRefusal.Effect)] = [
      ("rateLimited", .retryOffer),
      ("busy", .stop(.busy)),
      ("noRoom", .stop(.noRoom)),
      ("cantSave", .stop(.cantSave)),
      ("storage", .stop(.cantSave)),
      ("locked", .stop(.locked)),
      ("background", .stop(.background)),
      ("unconsented", .stop(.notAllowed)),
      ("cancelled", .stop(.stoppedOnMac)),
      ("declined", .stop(.stoppedOnMac)),
      ("hashMismatch", .item(.changed)),
      ("invalid", .item(.refused)),
      ("failed", .item(.refused)),
      ("timeout", .stop(.lost)),
      ("disconnected", .stop(.lost)),
    ]
    // The screen's vocabulary, from sendFilesContract.ts: an outcome outside it
    // would leave the person with nothing to read.
    let stops: Set<String> = [
      "cancelled", "stopped-on-mac", "lost", "locked", "not-allowed", "no-room", "cant-save",
      "busy", "background",
    ]
    let itemReasons: Set<String> = ["unreadable", "changed", "too-large", "refused", "no-answer"]
    for (reason, effect) in expected {
      let decided = HomeFilesRefusal.decide(reason)
      try expect(decided == effect, "\(reason) decided \(decided)")
      switch decided {
      case .retryOffer: break
      case .stop(let stop):
        try expect(stops.contains(stop.rawValue), "\(stop.rawValue) has no words on the screen")
      case .item(let why):
        try expect(itemReasons.contains(why.rawValue), "\(why.rawValue) has no words on the screen")
      }
    }
    for reason in ["someFutureReason", "", "NO ROOM", "noRoom (retry)"] {
      try expect(HomeFilesRefusal.decide(reason) == .item(.refused), "\(reason) is not a plain fallback")
    }
  }

  // MARK: - Scripted Mac cases

  static func makeSession(
    _ recorder: Recorder, store: HomeFilePickStore, mac: ScriptedMac,
    authority: HomeFilesAuthority = .open,
    available: @escaping () -> Bool = { true },
    active: @escaping () -> Bool = { true },
    idle: @escaping (Bool) -> Void = { _ in },
    timing: HomeFilesTiming = .init(
      notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.01,
      acceptDeadline: 5, idleTimeout: 5, tick: 0.05, progressInterval: 0),
    observe: ((HomeFilesSnapshot) -> Void)? = nil
  ) -> HomeFileSession {
    HomeFileSession(
      owner: 1, picks: store, authority: authority,
      select: { _, _ in
        MirrorHomeSelection(
          revision: "rev", current: { true }, observe: { _ in {} }, removed: {},
          savedWiFi: { true })
      },
      dial: { _, _, _, _ in
        let connection = try await mac.dial()
        return MirrorAuthenticatedConnection(connection: connection, close: { connection.forceCancel() })
      },
      helloValues: { ("0.7.0", "364", "iPhone") },
      available: available, isAppActive: active,
      setIdleTimerDisabled: idle,
      timing: timing,
      onSnapshot: { snapshot in
        recorder.snapshots.append(snapshot)
        observe?(snapshot)
      })
  }

  /// The exact-owner gate, counting each handoff and running `hook` after the
  /// handoff's bytes were given to the socket: the probe can act at that instant.
  static func hooked(_ hook: Box<(Int) -> Void>) -> HomeFilesAuthority {
    let count = Box(0)
    return HomeFilesAuthority(
      isCurrent: { true },
      whileActive: { commit in
        let ok = commit()
        if ok {
          count.v += 1
          hook.v(count.v)
        }
        return ok
      })
  }

  static func expect(_ ok: Bool, _ what: @autoclosure () -> String) throws {
    if !ok { throw ProbeFault(description: what()) }
  }

  static func receipt(_ id: String, _ name: String) -> [String: Any] {
    ["id": id, "verified": true, "savedFolder": "/Users/me/Downloads", "savedName": name]
  }

  static func makeSparse(_ root: URL, _ name: String, bytes: UInt64) throws -> URL {
    let url = root.appendingPathComponent(name)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: bytes)
    try handle.close()
    return url
  }

  static func waitFor(_ timeout: TimeInterval, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  static func root() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "home-files-probe-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }

  static func makeFile(_ root: URL, _ name: String, bytes: Int) throws -> URL {
    let url = root.appendingPathComponent(name)
    var data = Data(count: bytes)
    for index in data.indices { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
    try data.write(to: url)
    return url
  }

  static func adopt(_ store: HomeFilePickStore, _ url: URL) throws -> HomeFileRecord {
    switch store.adopt(source: url, suggestedName: url.lastPathComponent, cancel: { false }) {
    case .success(let record): return record
    case .failure(let reason): throw reason
    }
  }

  static let grant = UUID(uuidString: "AAAABBBB-CCCC-DDDD-EEEE-FFFF00001111")!

  static func grantedList(extra: [String: Any] = [:]) -> [String: Any] {
    var object: [String: Any] = [
      "filesOnly": 1, "locked": false, "hostFileReceive": 1, "uploadGrant": grant.uuidString,
    ]
    for (key, value) in extra { object[key] = value }
    return object
  }

  static func exactHelloAndNoEarlySend() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "note.txt", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    guard let hello = try await mac.readFrameAsync(timeout: 3) else { throw ProbeError.unexpected }
    precondition(hello.kind == 23)
    precondition(String(decoding: hello.payload, as: UTF8.self) == expectedHello)
    // After the Hello the Mac allows ping, goodbye and upload frames only.
    mac.allowedKinds = [10, 22, 209]

    session.send([record.id])
    try await mac.expectNoUploadAsync(timeout: 0.2)

    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeError.unexpected }
    precondition(offer.json?["name"] as? String == "note.txt")
    precondition(offer.json?["uploadGrant"] as? String == grant.uuidString)
    session.close()
  }

  static func olderMacWithoutAnswer() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "old.txt", bytes: 10))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    session.send([record.id])
    // A legacy general list: no filesOnly answer.
    try mac.sendJSON(2, ["macName": "Studio", "protocol": 1, "windows": [], "locked": false,
                         "hostFileReceive": 1])
    guard await waitFor(3, { recorder.last?.link == .outdated }) else { throw ProbeError.unexpected }
    try await mac.expectNoUploadAsync(timeout: 0.3)
    session.close()
  }

  static func lateGrantWins() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "late.txt", bytes: 10))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, ["filesOnly": 1, "locked": false])
    guard await waitFor(3, { recorder.last?.link == .notAllowed }) else { throw ProbeError.unexpected }
    session.send([record.id])
    try await mac.expectNoUploadAsync(timeout: 0.2)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    guard let upload = try await mac.readUploadAsync(timeout: 3) else { throw ProbeError.unexpected }
    precondition(UploadFrame(upload)?.op == .offer)
    session.close()
  }

  static func windowOfOneAndFour() async throws {
    for (window, expected) in [(65536, 1), (4 * 65536, 4)] {
      let root = try root()
      defer { try? FileManager.default.removeItem(at: root) }
      let store = HomeFilePickStore(owner: "1", root: root)
      let record = try adopt(store, try makeFile(root, "big.bin", bytes: 300 * 1024))
      let recorder = Recorder()
      let mac = try ScriptedMac()
      let session = makeSession(recorder, store: store, mac: mac)
      session.start(macId: "paired", revision: "rev")
      guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
      _ = try await mac.readFrameAsync(timeout: 3)
      try mac.sendJSON(2, grantedList())
      guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
      session.send([record.id])
      guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
        throw ProbeError.unexpected
      }
      try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": window])
      var chunks = 0
      while let next = try await mac.readUploadAsync(timeout: 0.2) {
        guard let frame = UploadFrame(next), frame.op == .chunk else { continue }
        chunks += 1
      }
      precondition(chunks == expected, "window \(window) gave \(chunks)")
      session.close()
    }
  }

  static func grantLostMidFile() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "lost.bin", bytes: 200 * 1024))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let first = try await mac.readUploadAsync(timeout: 3), UploadFrame(first)?.op == .chunk else {
      throw ProbeError.unexpected
    }
    try mac.sendJSON(2, ["filesOnly": 1, "locked": true])
    guard await waitFor(3, { recorder.last?.stop == .locked }) else { throw ProbeError.unexpected }
    // No further chunk crosses after the grant is gone.
    while let next = try await mac.readUploadAsync(timeout: 0.3) {
      precondition(UploadFrame(next)?.op != .chunk)
    }
    precondition(recorder.last?.items.first?.state == .failed)
    session.close()
  }

  static func fileChangedBetweenReads() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "change.bin", bytes: 128 * 1024))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let first = try await mac.readUploadAsync(timeout: 3), UploadFrame(first)?.op == .chunk else {
      throw ProbeError.unexpected
    }
    // Rewrite our copy in place, same size, before the ack lets the next read
    // start. (A path replacement would leave our held descriptor on the old
    // inode, which is why it must be the same file that changes.)
    let folder = try FileManager.default.contentsOfDirectory(atPath: root.path)
      .first { $0.hasPrefix(HomeFilePickStore.folderPrefix) }!
    let copy = root.appendingPathComponent(folder).appendingPathComponent(record.storageName)
    let writer = open(copy.path, O_WRONLY)
    precondition(writer >= 0)
    var byte: UInt8 = 0x7F
    for offset in stride(from: 0, to: 128 * 1024, by: 4096) {
      precondition(pwrite(writer, &byte, 1, off_t(offset)) == 1)
    }
    Darwin.close(writer)
    try mac.sendUpload(16, ["id": offer.json?["id"] as? String ?? "", "received": 65536])
    guard await waitFor(3, { recorder.last?.items.first?.reason == .changed }) else {
      throw ProbeError.unexpected
    }
    session.close()
  }

  static func zeroBytes() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "empty.txt", bytes: 0))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    precondition(offer.json?["size"] as? Int == 0)
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    try mac.sendUpload(17, [
      "id": offer.json?["id"] as? String ?? "", "verified": true,
      "savedFolder": "/Users/me/Downloads/AppShare", "savedName": "empty.txt",
    ])
    guard await waitFor(3, { recorder.last?.items.first?.state == .sent }) else {
      throw ProbeError.unexpected
    }
    precondition(recorder.last?.items.first?.savedName == "empty.txt")
    try await mac.expectNoUploadAsync(timeout: 0.3)
    session.close()
  }

  static func tooLarge() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("huge.bin")
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: HomeFilesLimits.maxFileSize + 1)
    try handle.close()
    let store = HomeFilePickStore(owner: "1", root: root)
    switch store.adopt(source: url, suggestedName: "huge.bin", cancel: { false }) {
    case .success: throw ProbeError.unexpected
    case .failure(let reason): precondition(reason == .tooLarge)
    }
    precondition(store.count == 0)
  }

  static func receiptLost() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "last.bin", bytes: 65536))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let first = try await mac.readUploadAsync(timeout: 3), UploadFrame(first)?.op == .chunk else {
      throw ProbeError.unexpected
    }
    try mac.sendUpload(16, ["id": offer.json?["id"] as? String ?? "", "received": 65536])
    guard await waitFor(3, { recorder.last?.items.first?.state == .unconfirmed }) else {
      throw ProbeError.unexpected
    }
    // No automatic resend while the socket is still up.
    try await mac.expectNoUploadAsync(timeout: 0.3)
    // The Mac never sends the receipt and the link drops.
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.stop == .lost }) else { throw ProbeError.unexpected }
    precondition(recorder.last?.items.first?.state == .unconfirmed)
    session.close()
  }

  static func stopWhileWriteBlocked() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "blocked.bin", bytes: 1 << 20))
    let recorder = Recorder()
    let mac = try ScriptedMac(receiveWindow: 4096)
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    // A 64 KiB window and a tiny receive buffer: the next chunk write blocks.
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    try await Task.sleep(for: .milliseconds(200))
    session.stop()
    guard await waitFor(3, { recorder.last?.stop == .cancelled }) else { throw ProbeError.unexpected }
    session.close()
  }

  static func duplicatesAndRestart() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "first.bin", bytes: 128 * 1024))
    let second = try adopt(store, try makeFile(root, "second.bin", bytes: 8))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    // The same id twice is one offer.
    session.send([first.id, first.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload) else {
      throw ProbeError.unexpected
    }
    precondition(offer.op == .offer)
    let firstId = offer.json?["id"] as? String ?? ""
    try mac.sendUpload(14, ["id": firstId, "window": 65536])
    guard let chunk = try await mac.readUploadAsync(timeout: 3), UploadFrame(chunk)?.op == .chunk else {
      throw ProbeError.unexpected
    }
    // Stop the first batch, then start a second: the second must still go.
    session.stop()
    session.send([second.id])
    var sawCancel = false
    let deadline = Date().addingTimeInterval(4)
    while Date() < deadline {
      guard let next = try await mac.readUploadAsync(timeout: 0.5), let frame = UploadFrame(next) else {
        continue
      }
      if frame.op == .cancel, frame.json?["id"] as? String == firstId { sawCancel = true }
      if frame.op == .offer, frame.json?["name"] as? String == "second.bin" {
        precondition(sawCancel, "the old transfer must be cancelled before the next offer")
        session.close()
        return
      }
    }
    throw ProbeError.unexpected
  }

  static func reopenAfterFailedConnect() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    var available = false
    let session = makeSession(recorder, store: store, mac: mac, available: { available })
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { recorder.last?.link == .unreachable }) else { throw ProbeError.unexpected }
    // Try Again: the same owner reconnects after a failed connect.
    available = true
    session.reopen(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    guard let hello = try await mac.readFrameAsync(timeout: 3) else { throw ProbeError.unexpected }
    precondition(hello.kind == 23)
    session.close()
  }

  static func lateHelloDialAgain() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    guard let first = try await mac.readFrameAsync(timeout: 3) else { throw ProbeError.unexpected }
    precondition(first.kind == 23)
    // The Mac closed the link (a late Hello counts as a viewer): dialing
    // again is the only recovery, and it sends a fresh Hello first.
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    session.reopen(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.connectionCount == 2 }) else { throw ProbeError.unexpected }
    guard let second = try await mac.readFrameAsync(timeout: 5) else { throw ProbeError.unexpected }
    precondition(second.kind == 23)
    precondition(String(decoding: second.payload, as: UTF8.self) == expectedHello)
    session.close()
  }

  static func closeDeletesOnlyOurCopies() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let outside = root.appendingPathComponent("keep.txt")
    try Data([1, 2, 3]).write(to: outside)
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "one.txt", bytes: 5))
    let second = try adopt(store, try makeFile(root, "two.txt", bytes: 6))
    let folder = try FileManager.default.contentsOfDirectory(atPath: root.path)
      .first { $0.hasPrefix(HomeFilePickStore.folderPrefix) }!
    store.close()
    precondition(FileManager.default.fileExists(atPath: outside.path))
    // close cleans up off the main thread; wait for it.
    let folderPath = root.appendingPathComponent(folder).path
    let deadline = Date().addingTimeInterval(2)
    while FileManager.default.fileExists(atPath: folderPath), Date() < deadline {
      usleep(10_000)
    }
    precondition(!FileManager.default.fileExists(atPath: folderPath))
    precondition(!store.contains(first.id) && !store.contains(second.id))
  }

  // MARK: - Review findings (r13-send-ios-fix)

  /// Finding 1: Stop while the last piece is being written must leave the item
  /// unconfirmed, never ready: the Mac may already hold every byte.
  static func stopAfterLastPiece() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "last.bin", bytes: 1000))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let hook = Box<(Int) -> Void>({ _ in })
    let session = makeSession(recorder, store: store, mac: mac, authority: hooked(hook))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    // Handoff 3 is the only chunk: its bytes are queued, then the tap lands.
    hook.v = { count in
      guard count == 3 else { return }
      // The tap lands while the piece is still being written: queued behind
      // the handoff, it is processed before the write can return.
      Task { @MainActor in session.stop() }
      Thread.sleep(forTimeInterval: 0.02)
    }
    session.send([record.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    guard await waitFor(3, { recorder.last?.stop != nil }) else { throw ProbeError.unexpected }
    let state = recorder.last?.items.first?.state
    try expect(
      state == .unconfirmed,
      "Stop during the last piece must leave it unconfirmed, got \(state?.rawValue ?? "none")")
    session.close()
  }

  /// Steady main-thread work, as list rendering would give.
  static func load(_ on: Box<Bool>, chains: Int = 3) {
    for _ in 0..<chains {
      func step() {
        guard on.v else { return }
        Thread.sleep(forTimeInterval: 0.002)
        DispatchQueue.main.async { step() }
      }
      DispatchQueue.main.async { step() }
    }
  }

  /// Finding 2: a receipt that arrives while its piece is still being written
  /// is kept; with the piece counted only after the write it is dropped and a
  /// saved file ends unconfirmed. A busy main thread is the real 60 Hz case.
  static func receiptDuringPieceWrite() async throws {
    let runs = 10
    var lost = 0
    for _ in 0..<runs {
      let root = try root()
      defer { try? FileManager.default.removeItem(at: root) }
      let store = HomeFilePickStore(owner: "1", root: root)
      let record = try adopt(store, try makeFile(root, "busy.bin", bytes: 1000))
      let recorder = Recorder()
      let mac = try ScriptedMac()
      let hook = Box<(Int) -> Void>({ _ in })
      let session = makeSession(recorder, store: store, mac: mac, authority: hooked(hook))
      session.start(macId: "paired", revision: "rev")
      guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
      _ = try await mac.readFrameAsync(timeout: 3)
      try mac.sendJSON(2, grantedList())
      guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
      let busy = Box(true)
      load(busy)
      let offerID = Box("")
      hook.v = { count in
        guard count == 3 else { return }
        try? mac.sendUpload(17, receipt(offerID.v, "busy.bin"))
        // Give the receipt's main-actor hops time to run before the write's
        // continuation can: that is the fast-reply order the bug drops.
        for _ in 0..<200 { DispatchQueue.main.async { Thread.sleep(forTimeInterval: 0.0005) } }
        Thread.sleep(forTimeInterval: 0.02)
      }
      session.send([record.id])
      guard let offer = try await mac.readUploadAsync(timeout: 3),
        let frame = UploadFrame(offer), frame.op == .offer
      else { busy.v = false; throw ProbeError.unexpected }
      offerID.v = frame.json?["id"] as? String ?? ""
      try mac.sendUpload(14, ["id": offerID.v, "window": 65536])
      guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
      else { busy.v = false; throw ProbeError.unexpected }
      if !(await waitFor(1, { recorder.last?.items.first?.state == .sent })) { lost += 1 }
      busy.v = false
      session.close()
    }
    try expect(lost == 0, "the receipt was ignored in \(lost) of \(runs) sends under main-thread load")
  }

  /// Finding 3: with no live link, Send Remaining reconnects once by itself and
  /// the queued pick goes out when the grant arrives; a failed dial is not
  /// repeated until the person taps again.
  static func sendRemainingRedials() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "again.bin", bytes: 1000))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard await waitFor(3, { mac.connectionCount == 2 }) else {
      throw ProbeFault(description: "Send Remaining did not reconnect")
    }
    guard let hello = try await mac.readFrameAsync(timeout: 3), hello.kind == 23
    else { throw ProbeError.unexpected }
    try? await Task.sleep(for: .milliseconds(400))
    try expect(mac.connectionCount == 2, "exactly one dial per tap, got \(mac.connectionCount)")
    try mac.sendJSON(2, grantedList())
    guard let upload = try await mac.readUploadAsync(timeout: 3), UploadFrame(upload)?.op == .offer
    else { throw ProbeFault(description: "the queued pick did not go out after the grant") }
    session.close()
  }

  /// Finding 4: closing while a large copy runs must not hold the main thread.
  static func closeDuringCopy() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let url = try makeSparse(root, "big.mov", bytes: 2 << 30)
    let started = Box(false)
    let copy = Task.detached {
      store.adopt(source: url, suggestedName: "big.mov", cancel: { started.v = true; return false })
    }
    guard await waitFor(2, { started.v }) else { throw ProbeError.unexpected }
    let at = Date()
    store.close()
    let held = Int(Date().timeIntervalSince(at) * 1000)
    _ = await copy.value
    try expect(held < 100, "close() held the main thread \(held) ms during a 2 GiB copy")
  }

  /// Finding 5: Photos' suggested name has no extension; the type must survive.
  static func photoNameKeepsExtension() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let url = try makeFile(root, "IMG_0001.HEIC", bytes: 10)
    guard case .success(let record) = store.adopt(
      source: url, suggestedName: "IMG_0001", cancel: { false })
    else { throw ProbeError.unexpected }
    try expect(
      record.name.lowercased().hasSuffix(".heic"),
      "an extensionless suggested name keeps the provider's type: \(record.name)")
  }

  /// Finding 6: an inactive app (Control Centre, a call banner) may still send;
  /// only the background refuses writes.
  static func inactiveIsNotBackground() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "inactive.bin", bytes: 128 * 1024))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let inactive = Box(false)
    let session = makeSession(
      recorder, store: store, mac: mac, active: { !inactive.v },
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.01,
        acceptDeadline: 5, idleTimeout: 5, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    guard let first = try await mac.readUploadAsync(timeout: 3), UploadFrame(first)?.op == .chunk
    else { throw ProbeError.unexpected }
    inactive.v = true
    try mac.sendUpload(16, ["id": frame.json?["id"] as? String ?? "", "received": 65536])
    guard let second = try await mac.readUploadAsync(timeout: 1), UploadFrame(second)?.op == .chunk
    else { throw ProbeFault(description: "an inactive app must keep sending") }
    inactive.v = false
    try expect(recorder.last?.stop == nil, "no stop while merely inactive")
    session.close()
  }

  /// The phone stays awake only while a file is actually going out, and lets
  /// go when the batch finishes.
  static func idleTimerOnlyWhileSending() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "awake.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let idle = Box<[Bool]>([])
    let session = makeSession(recorder, store: store, mac: mac, idle: { idle.v.append($0) })
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    try mac.sendUpload(17, receipt(frame.json?["id"] as? String ?? "", "awake.bin"))
    guard await waitFor(3, { recorder.last?.items.first?.state == .sent }) else {
      throw ProbeError.unexpected
    }
    guard await waitFor(2, { idle.v == [true, false] }) else {
      throw ProbeFault(description: "wake exactly while sending, got \(idle.v)")
    }
    session.close()
  }

  /// Finding 7: a link lost while the hash runs returns the item to ready and
  /// a Try Again tap is answered, not silently ignored.
  static func linkLostWhileHashing() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    let big = try adopt(store, try makeSparse(root, "big.mov", bytes: 1 << 30))
    session.picked()
    session.send([big.id])
    guard await waitFor(2, { recorder.last?.items.first?.state == .preparing } )
    else { throw ProbeError.unexpected }
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    let before = recorder.snapshots.count
    session.reopen(macId: "paired", revision: "rev")
    try expect(
      recorder.snapshots.count > before,
      "Try Again must send a snapshot while the hash still runs")
    guard await waitFor(5, { recorder.last?.items.first?.state != .preparing }) else {
      throw ProbeFault(description: "the item must leave preparing after a lost link")
    }
    session.close()
  }

  /// Finding 7: a link lost during the retry wait must not leave the item
  /// "sending" for ever.
  static func linkLostInRetryWait() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "retry.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(18, ["id": frame.json?["id"] as? String ?? "", "reason": "rateLimited"])
    try? await Task.sleep(for: .milliseconds(200))
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.sending == false }) else { throw ProbeError.unexpected }
    let state = recorder.last?.items.first?.state
    try expect(
      state != .sending, "a lost link in the retry wait must not leave it sending, got \(state?.rawValue ?? "none")")
    session.close()
  }

  /// A Mac that keeps refusing with `rateLimited` ends with its own stop, so
  /// the screen can say to wait and try again instead of a generic refusal.
  static func rateLimitedEndsWithItsOwnStop() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "slow.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    for _ in 0..<3 {
      guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
        frame.op == .offer
      else { throw ProbeError.unexpected }
      try mac.sendUpload(
        18, ["id": frame.json?["id"] as? String ?? "", "reason": "rateLimited"])
    }
    guard await waitFor(5, { recorder.last?.stop == .rateLimited }) else {
      throw ProbeFault(description: "rateLimited must end with its own stop")
    }
    session.close()
  }

  /// Finding 8: when the admission ends, the socket is closed too.
  static func socketClosedAfterAuthorityEnds() async throws {
    let on = Box(true)
    let authority = HomeFilesAuthority(isCurrent: { on.v }, whileActive: { c in on.v && c() })
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac, authority: authority)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    on.v = false
    guard await waitFor(2, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    var ended = false
    for _ in 0..<3 where !ended {
      do { _ = try await mac.readFrameAsync(timeout: 1.2) } catch { ended = true }
    }
    try expect(ended, "the socket must be closed when the admission ends")
    session.close()
  }

  /// Finding 8: the close of an old socket must not end the link that replaced it.
  static func oldSocketCannotEndNewLink() async throws {
    let on = Box(true)
    let authority = HomeFilesAuthority(isCurrent: { on.v }, whileActive: { c in on.v && c() })
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "again.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac, authority: authority)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    on.v = false
    guard await waitFor(2, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    try? await Task.sleep(for: .milliseconds(100))
    on.v = true
    session.reopen(macId: "paired", revision: "rev")
    guard await waitFor(2, { mac.connectionCount == 2 }) else { throw ProbeError.unexpected }
    try? await Task.sleep(for: .milliseconds(150))
    try mac.sendJSON(2, grantedList())
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 2), UploadFrame(upload)?.op == .offer
    else {
      throw ProbeFault(description: "the old socket's close must not end the new link")
    }
    session.close()
  }

  /// Finding 9: a Stop also stops a file added while the first one was sending.
  static func stopStopsQueuedSend() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "a.bin", bytes: 200 * 1024))
    let second = try adopt(store, try makeFile(root, "b.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    session.send([second.id])
    session.stop()
    var offered = false
    while let next = try await mac.readUploadAsync(timeout: 0.5), let frame = UploadFrame(next) {
      if frame.op == .offer, frame.json?["name"] as? String == "b.bin" { offered = true }
    }
    try expect(!offered, "a Stop must also stop the file added during the send")
    session.close()
  }

  /// Finding 10: Stop then Send in the offer gap still sends the new file.
  static func stopThenSendInGap() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "a.bin", bytes: 100))
    let second = try adopt(store, try makeFile(root, "b.bin", bytes: 100))
    let third = try adopt(store, try makeFile(root, "c.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.55,
        acceptDeadline: 5, idleTimeout: 5, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id, second.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    try mac.sendUpload(17, receipt(frame.json?["id"] as? String ?? "", "a.bin"))
    guard await waitFor(1, {
      recorder.last?.items.count == 3 && recorder.last?.items[1].state == .sending
    }) else { throw ProbeError.unexpected }
    session.stop()
    session.send([third.id])
    var offered = false
    let deadline = Date().addingTimeInterval(2)
    while !offered, Date() < deadline {
      guard let next = try await mac.readUploadAsync(timeout: 0.5), let frame = UploadFrame(next) else {
        continue
      }
      if frame.op == .offer, frame.json?["name"] as? String == "c.bin" { offered = true }
    }
    try expect(offered, "a Send after a Stop in the offer gap must still go")
    session.close()
  }

  /// Finding 11: an empty file with no receipt is unconfirmed, never failed:
  /// a failed row can be sent again and saved twice.
  static func emptyFileWithoutReceipt() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "empty.txt", bytes: 0))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.01,
        acceptDeadline: 5, idleTimeout: 0.5, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let offer = try await mac.readUploadAsync(timeout: 3), let frame = UploadFrame(offer),
      frame.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": frame.json?["id"] as? String ?? "", "window": 65536])
    // Past the idle timeout: the no-piece branch must not turn it into a failed
    // row, which the screen can send again.
    try? await Task.sleep(for: .seconds(1.2))
    let state = recorder.last?.items.first?.state
    try expect(
      state == .unconfirmed, "an empty file without a receipt must be unconfirmed, got \(state?.rawValue ?? "none")")
    session.close()
  }

  static func folders(_ root: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: root.path)
      .filter { $0.hasPrefix(HomeFilePickStore.folderPrefix) }
  }

  /// Finding 13: a copy that starts after close is refused and leaves no folder.
  static func adoptAfterClose() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let url = try makeFile(root, "late.bin", bytes: 10)
    _ = try adopt(store, url)
    store.close()
    guard await waitFor(2, { (try? self.folders(root))?.isEmpty == true })
    else { throw ProbeError.unexpected }
    if case .success = store.adopt(source: url, suggestedName: "late.bin", cancel: { false }) {
      throw ProbeFault(description: "a closed store must refuse a pick")
    }
    try? await Task.sleep(for: .milliseconds(100))
    try expect(try folders(root).isEmpty, "no copy folder may be made after close")
  }

  /// Finding 13: copies left by a crash go when the screen starts, not on the
  /// next pick.
  static func oldCopiesSweptAtStart() async throws {
    let tmp = FileManager.default.temporaryDirectory
    let old = tmp.appendingPathComponent(
      HomeFilePickStore.folderPrefix + UUID().uuidString.lowercased())
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: false)
    try Data([1]).write(to: old.appendingPathComponent("x.bin"))
    let store = HomeFilePickStore(owner: "9")
    _ = store.count
    guard await waitFor(2, { !FileManager.default.fileExists(atPath: old.path) }) else {
      throw ProbeFault(description: "last run's copy is still there after the screen opened")
    }
  }

  /// Finding 16: Remove works after a failed connect, when the run has ended.
  static func removeAfterFailedConnect() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "gone.bin", bytes: 10))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac, available: { false })
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(2, { recorder.last?.link == .unreachable })
    else { throw ProbeError.unexpected }
    session.remove(record.id)
    try expect(
      recorder.last?.items.isEmpty == true, "Remove must work after a failed connect")
    session.close()
  }

  // MARK: - The second send review

  /// Finding 1: leaving the app really ends the admission. A later tap must
  /// take the current one again and reconnect, not run against the dead one.
  static func sendAfterAdmissionEnds() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "return.bin", bytes: 1000))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let module = UUID()
    let lifecycle = MirrorModuleLifecycle()
    lifecycle.activate(module)
    let latest = Box(try lifecycle.admission(for: module).get())
    let authority = HomeFilesAuthority(
      isCurrent: { latest.v.failure == nil },
      whileActive: { latest.v.whileActive($0) },
      renew: {
        guard let next = try? lifecycle.admission(for: module).get() else { return false }
        latest.v = next
        return true
      })
    let session = makeSession(recorder, store: store, mac: mac, authority: authority)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    // The app leaves: the admission really ends.
    lifecycle.enterBackground(module)
    guard await waitFor(3, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    try? await Task.sleep(for: .milliseconds(300))
    // It comes back with a new admission, and the person taps Send Remaining.
    lifecycle.enterForeground(module)
    session.send([record.id])
    guard await waitFor(3, { mac.connectionCount == 2 }) else {
      throw ProbeFault(description: "Send Remaining after an ended admission did not reconnect")
    }
    guard let hello = try await mac.readFrameAsync(timeout: 3), hello.kind == 23 else {
      throw ProbeError.unexpected
    }
    try mac.sendJSON(2, grantedList())
    guard let upload = try await mac.readUploadAsync(timeout: 3), UploadFrame(upload)?.op == .offer
    else { throw ProbeFault(description: "the queued pick did not go out after the renewed admission") }
    session.close()
  }

  /// Finding 2: a failed dial clears its queue, so the next tap is a new
  /// attempt with an event, never a silent no-op.
  static func failedDialClearsQueue() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "retry.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let available = Box(false)
    let session = makeSession(recorder, store: store, mac: mac, available: { available.v })
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { recorder.last?.link == .unreachable }) else { throw ProbeError.unexpected }
    // The pick is queued, then the dial fails.
    session.send([record.id])
    try? await Task.sleep(for: .milliseconds(300))
    available.v = true
    session.send([record.id])
    guard await waitFor(3, { mac.isConnected }) else {
      throw ProbeFault(description: "the tap after a failed dial did not dial again")
    }
    guard let hello = try await mac.readFrameAsync(timeout: 3), hello.kind == 23 else {
      throw ProbeError.unexpected
    }
    try mac.sendJSON(2, grantedList())
    guard let upload = try await mac.readUploadAsync(timeout: 3), UploadFrame(upload)?.op == .offer
    else { throw ProbeFault(description: "the queued pick was never offered") }
    session.close()
  }

  /// Finding 3: a lock between two files is a stop with a reason, never a
  /// batch left "sending" for ever.
  static func lockInOfferGapStops() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "one.bin", bytes: 100))
    let second = try adopt(store, try makeFile(root, "two.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 1,
        acceptDeadline: 5, idleTimeout: 5, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id, second.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    try mac.sendUpload(17, receipt(offer.json?["id"] as? String ?? "", "one.bin"))
    // The second file is in the offer gap when the Mac locks.
    guard await waitFor(2, {
      recorder.last?.items.contains { $0.id == second.id && $0.state == .sending } == true
    }) else { throw ProbeError.unexpected }
    try mac.sendJSON(2, ["filesOnly": 1, "locked": true])
    guard await waitFor(3, { recorder.last?.sending == false && recorder.last?.stop == .locked })
    else {
      throw ProbeFault(description: "a lock in the offer gap must end the batch as locked")
    }
    session.close()
  }

  /// Finding 8: a Stop that lands right after a receipt must not hide the
  /// saved file. The row stays sent, never "not confirmed".
  static func stopAfterReceiptKeepsSent() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "saved.bin", bytes: 1000))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let fired = Box(false)
    var session: HomeFileSession?
    session = makeSession(
      recorder, store: store, mac: mac,
      observe: { snapshot in
        guard !fired.v, snapshot.items.first?.state == .sent else { return }
        fired.v = true
        session?.stop()
      })
    guard let session else { throw ProbeFault(description: "f21 guard 1") }
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeFault(description: "f21 guard 2") }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeFault(description: "f21 guard 3") }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeFault(description: "f21 guard 4") }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeFault(description: "f21 guard 5") }
    try mac.sendUpload(17, receipt(offer.json?["id"] as? String ?? "", "saved.bin"))
    guard await waitFor(3, { recorder.last?.stop == .cancelled }) else { throw ProbeFault(description: "f21 guard 6") }
    let state = recorder.last?.items.first?.state
    try expect(
      state == .sent, "a Stop after the receipt must keep the row sent, got \(state?.rawValue ?? "none")")
    session.close()
  }

  /// The added point: the next file is read while the current one sends, so
  /// the Mac's 2.5 s wait between files never covers a full read.
  static func nextFileReadAhead() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "small.bin", bytes: 1000))
    let second = try adopt(store, try makeSparse(root, "slow.bin", bytes: 256 << 20))
    // A phone reads a big file slowly; the pause makes the second file slow
    // to prepare here too, without touching the first file's one chunk.
    store.setHashPause(0.001)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.01,
        acceptDeadline: 5, idleTimeout: 30, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id, second.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    // Give the read-ahead of the second file time to finish.
    try? await Task.sleep(for: .seconds(8))
    let at = Date()
    try mac.sendUpload(17, receipt(offer.json?["id"] as? String ?? "", "small.bin"))
    guard let next = try await mac.readUploadAsync(timeout: 10), let frame = UploadFrame(next),
      frame.op == .offer, frame.json?["name"] as? String == "slow.bin"
    else { throw ProbeError.unexpected }
    let gap = Date().timeIntervalSince(at)
    try expect(gap < 2, "the next offer came \(String(format: "%.2f", gap)) s after the first file ended")
    session.close()
  }

  /// A timeout that lands in the wait before an offer is not carried to the
  /// next file: the lock ends that batch, and the next offer starts clean.
  static func timedOutDoesNotCarry() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "one.bin", bytes: 100))
    let second = try adopt(store, try makeFile(root, "two.bin", bytes: 100))
    let third = try adopt(store, try makeFile(root, "three.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 1.5,
        acceptDeadline: 0.5, idleTimeout: 5, tick: 0.02, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id, second.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": offer.json?["id"] as? String ?? "", "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 3), UploadFrame(piece)?.op == .chunk
    else { throw ProbeError.unexpected }
    try mac.sendUpload(17, receipt(offer.json?["id"] as? String ?? "", "one.bin"))
    // The second file waits before its offer; its accept deadline passes
    // and then the Mac locks, so the grant branch wins with the timeout
    // flag still set.
    guard await waitFor(2, {
      recorder.last?.items.contains { $0.id == second.id && $0.state == .sending } == true
    }) else { throw ProbeError.unexpected }
    try? await Task.sleep(for: .milliseconds(800))
    try mac.sendJSON(2, ["filesOnly": 1, "locked": true])
    guard await waitFor(3, { recorder.last?.sending == false && recorder.last?.stop == .locked })
    else { throw ProbeError.unexpected }
    // The Mac is back: the next file must send, not fail on the old timeout.
    try mac.sendJSON(2, grantedList())
    guard await waitFor(2, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([third.id])
    guard let next = try await mac.readUploadAsync(timeout: 5), let nextOffer = UploadFrame(next),
      nextOffer.op == .offer
    else { throw ProbeError.unexpected }
    try mac.sendUpload(14, ["id": nextOffer.json?["id"] as? String ?? "", "window": 65536])
    guard let sent = try await mac.readUploadAsync(timeout: 2), UploadFrame(sent)?.op == .chunk
    else {
      throw ProbeFault(description: "the next file was failed by the previous file's timeout")
    }
    session.close()
  }

  // MARK: - The third send review

  /// Finding 1: the read-ahead chains on when one read finishes, so a small
  /// file in front of a large one does not leave the large one unread.
  static func smallBeforeLargeReadAhead() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let first = try adopt(store, try makeFile(root, "first.bin", bytes: 65536))
    let second = try adopt(store, try makeFile(root, "second.bin", bytes: 1000))
    let third = try adopt(store, try makeSparse(root, "third.bin", bytes: 32 << 20))
    store.setHashPause(0.002)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(
      recorder, store: store, mac: mac,
      timing: .init(
        notAllowedHint: 0.15, supportDeadline: 0.25, offerSpacing: 0.01,
        acceptDeadline: 10, idleTimeout: 30, tick: 0.05, progressInterval: 0))
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([first.id, second.id, third.id])
    guard let upload = try await mac.readUploadAsync(timeout: 5), let offer = UploadFrame(upload),
      offer.op == .offer
    else { throw ProbeError.unexpected }
    let offerID = offer.json?["id"] as? String ?? ""
    try mac.sendUpload(14, ["id": offerID, "window": 65536])
    guard let piece = try await mac.readUploadAsync(timeout: 5), UploadFrame(piece)?.op == .chunk else {
      throw ProbeError.unexpected
    }
    // A slow answer keeps the first file in flight while the next reads run.
    try? await Task.sleep(for: .seconds(2))
    try mac.sendUpload(16, ["id": offerID, "received": 65536])
    try mac.sendUpload(17, receipt(offerID, "first.bin"))
    guard let secondUpload = try await mac.readUploadAsync(timeout: 5),
      let secondOffer = UploadFrame(secondUpload), secondOffer.op == .offer
    else { throw ProbeError.unexpected }
    let secondID = secondOffer.json?["id"] as? String ?? ""
    try mac.sendUpload(14, ["id": secondID, "window": 65536])
    guard let secondPiece = try await mac.readUploadAsync(timeout: 5),
      UploadFrame(secondPiece)?.op == .chunk
    else { throw ProbeError.unexpected }
    let at = Date()
    try mac.sendUpload(17, receipt(secondID, "second.bin"))
    guard let thirdUpload = try await mac.readUploadAsync(timeout: 5),
      let thirdOffer = UploadFrame(thirdUpload), thirdOffer.op == .offer,
      thirdOffer.json?["name"] as? String == "third.bin"
    else { throw ProbeError.unexpected }
    let gap = Date().timeIntervalSince(at)
    try expect(gap < 0.5, "the third offer came \(String(format: "%.2f", gap)) s after the second ended")
    session.close()
  }

  /// Finding 3: leaving the app stops the batch with a reason, and a return
  /// reconnects without clearing it: only a new Send does that.
  static func backgroundReasonKept() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "kept.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let on = Box(true)
    let authority = HomeFilesAuthority(isCurrent: { on.v }, whileActive: { c in on.v && c() })
    let session = makeSession(recorder, store: store, mac: mac, authority: authority)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    // The app leaves: the module admission ends and the batch stops.
    on.v = false
    session.background()
    guard await waitFor(3, { recorder.last?.stop == .background }) else { throw ProbeError.unexpected }
    guard await waitFor(3, { !session.isLive }) else { throw ProbeError.unexpected }
    // It comes back with a fresh admission and reconnects.
    on.v = true
    session.reopen(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.connectionCount == 2 }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try expect(recorder.last?.stop == .background, "a return must keep the background reason")
    // A new Send is what clears it.
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard await waitFor(3, { recorder.last?.stop == nil }) else {
      throw ProbeFault(description: "Send must clear the old reason")
    }
    session.close()
  }

  /// A background that lands after the link already ended is still the reason
  /// the screen shows: the return reconnects and keeps it until a Send clears it.
  static func backgroundAfterLinkEndKept() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    // The link dies first; the app leaves before the screen is touched again.
    mac.shutdownWrite()
    guard await waitFor(3, { !session.isLive }) else { throw ProbeError.unexpected }
    session.background()
    // The return dials again and still says the send stopped because the app left.
    session.reopen(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.connectionCount == 2 }) else { throw ProbeError.unexpected }
    guard await waitFor(3, { recorder.last?.stop == .background }) else {
      throw ProbeFault(description: "the return must keep the background reason")
    }
    session.close()
  }

  /// Finding 4: a refused renew leaves nothing queued, so the next tap is a
  /// real attempt again, with a dial.
  static func refusedRenewKeepsQueueClean() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "renew.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let renewing = Box(false)
    let authority = HomeFilesAuthority(
      isCurrent: { true }, whileActive: { $0() }, renew: { renewing.v })
    let session = makeSession(recorder, store: store, mac: mac, authority: authority)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    mac.shutdownWrite()
    guard await waitFor(3, { recorder.last?.link == .closed }) else { throw ProbeError.unexpected }
    // The admission cannot be renewed: the tap is answered but nothing queues.
    session.send([record.id])
    try? await Task.sleep(for: .milliseconds(200))
    try expect(mac.connectionCount == 1, "a refused renew must not dial")
    // A later admission renews: the same tap must dial and send.
    renewing.v = true
    session.send([record.id])
    guard await waitFor(3, { mac.connectionCount == 2 }) else {
      throw ProbeFault(description: "the tap after a refused renew did nothing")
    }
    guard let hello = try await mac.readFrameAsync(timeout: 3), hello.kind == 23 else {
      throw ProbeError.unexpected
    }
    try mac.sendJSON(2, grantedList())
    guard let upload = try await mac.readUploadAsync(timeout: 3), UploadFrame(upload)?.op == .offer
    else { throw ProbeFault(description: "the queued file did not go after the renew") }
    session.close()
  }

  /// Finding 5: a tap that cannot start now is answered with the Mac's own
  /// reason, never queued in silence.
  static func queuedTapWhileLockedStops() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let record = try adopt(store, try makeFile(root, "wait.bin", bytes: 100))
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, ["filesOnly": 1, "locked": true])
    guard await waitFor(3, { recorder.last?.link == .locked }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard await waitFor(3, { recorder.last?.stop == .locked }) else {
      throw ProbeFault(description: "a Send while locked must say locked, not wait in silence")
    }
    // The Mac unlocks: the same file still goes with a new tap.
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([record.id])
    guard let upload = try await mac.readUploadAsync(timeout: 3), UploadFrame(upload)?.op == .offer
    else {
      throw ProbeFault(description: "the file did not go after the unlock")
    }
    session.close()
  }

  /// Finding 6: a stop during "Preparing" ends the row at once, without
  /// reading the whole file again.
  static func stopDuringPrepareEndsFast() async throws {
    let root = try root()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = HomeFilePickStore(owner: "1", root: root)
    let big = try adopt(store, try makeSparse(root, "big.mov", bytes: 32 << 20))
    store.setHashPause(0.002)
    let recorder = Recorder()
    let mac = try ScriptedMac()
    let session = makeSession(recorder, store: store, mac: mac)
    session.start(macId: "paired", revision: "rev")
    guard await waitFor(3, { mac.isConnected }) else { throw ProbeError.unexpected }
    _ = try await mac.readFrameAsync(timeout: 3)
    try mac.sendJSON(2, grantedList())
    guard await waitFor(3, { recorder.last?.link == .ready }) else { throw ProbeError.unexpected }
    session.send([big.id])
    guard await waitFor(2, { recorder.last?.items.first?.state == .preparing })
    else { throw ProbeError.unexpected }
    let at = Date()
    session.stop()
    guard await waitFor(1, { recorder.last?.items.first?.state == .ready }) else {
      throw ProbeFault(description: "the row stayed preparing after a stop")
    }
    let spent = Date().timeIntervalSince(at)
    try expect(spent < 0.5, "the stop took \(String(format: "%.2f", spent)) s, as if the file were read again")
    session.close()
  }

  // MARK: - Mirror and Terminal Hellos

  static func mirrorAndTerminalHellos() throws {
    func canonical(_ data: Data) throws -> String {
      let object = try JSONSerialization.jsonObject(with: data)
      let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      return String(decoding: sorted, as: UTF8.self)
    }
    // Captured from the base commit c19ba9f1 before any change in this lane.
    let mirrorBase =
      #"{"protocol":1,"viewerModes":1,"singleWindow":1,"build":"364","appVersion":"0.7.0","device":"iPhone"}"#
    let mirrorV2Base =
      #"{"viewerModes":1,"protocol":1,"build":"364","singleWindow":2,"appVersion":"0.7.0","device":"iPhone","mirrorControlConsent":1}"#
    let terminalBase =
      #"{"terminalConsent":1,"protocol":1,"viewerModes":1,"build":"364","appVersion":"0.7.0","device":"iPhone"}"#
    let mirror = try JSONEncoder().encode(
      MirrorNegotiatedHello(appVersion: "0.7.0", build: "364", protocolVersion: 1, device: "iPhone"))
    let mirrorV2 = try JSONEncoder().encode(
      MirrorNegotiatedHello(
        appVersion: "0.7.0", build: "364", protocolVersion: 1, device: "iPhone",
        singleWindow: 2, mirrorControlConsent: 1))
    let terminal = try JSONEncoder().encode(
      HomeTerminalHello(appVersion: "0.7.0", build: "364", device: "iPhone"))
    let mirrorNow = try canonical(mirror), mirrorWas = try canonical(Data(mirrorBase.utf8))
    let mirrorV2Now = try canonical(mirrorV2), mirrorV2Was = try canonical(Data(mirrorV2Base.utf8))
    let terminalNow = try canonical(terminal), terminalWas = try canonical(Data(terminalBase.utf8))
    precondition(mirrorNow == mirrorWas)
    precondition(mirrorV2Now == mirrorV2Was)
    precondition(terminalNow == terminalWas)
  }
}
