import Foundation
import Network

/// The dialer transfers one ready, authenticated paired-LAN connection with no app bytes exchanged.
/// It owns any resources that it has not yet returned, including when its deadline or task expires.
typealias MirrorLocalDialer = @MainActor (
  String, MirrorHomeSelection?, ContinuousClock.Instant, @escaping @Sendable () -> Bool
) async throws -> MirrorAuthenticatedConnection

final class MirrorAuthenticatedConnection: @unchecked Sendable {
  let connection: NWConnection
  let isCurrent: @Sendable () -> Bool
  let removed: @Sendable () -> Void
  private let lock = NSLock()
  private var dispose: (@Sendable () -> Void)?

  init(
    connection: NWConnection, isCurrent: @escaping @Sendable () -> Bool = { true },
    removed: @escaping @Sendable () -> Void = {}, close: @escaping @Sendable () -> Void
  ) {
    self.connection = connection
    self.isCurrent = isCurrent
    self.removed = removed
    self.dispose = close
  }

  func close() {
    let close = lock.withLock {
      let close = dispose
      dispose = nil
      return close
    }
    close?()
  }

  deinit { close() }
}

struct MirrorNegotiatedHello: Encodable {
  var appVersion: String?
  var build: String?
  var protocolVersion: Int?
  var device: String?
  let viewerModes = 1
  // Terminal omits both window and display-control negotiation.
  var singleWindow: Int? = 1
  var terminalConsent: Int? = nil
  var mirrorControlConsent: Int? = nil

  enum CodingKeys: String, CodingKey {
    case appVersion, build, device, viewerModes, singleWindow, terminalConsent, mirrorControlConsent
    case protocolVersion = "protocol"
  }
}

struct MirrorLivePicture {
  let grant: MirrorSession.PictureGrant
  let inbound: MirrorInbound
}

/// Admission runs in wire order. The sink may enqueue bounded decoder work with this exact tag.
struct MirrorLivePictureSink {
  let grant: @MainActor (Int) -> MirrorSession.PictureGrant?
  let accept: @MainActor (MirrorLivePicture) -> Void
}

enum MirrorLiveTransportError: Error {
  case timeout, closed, busy, invalidPacket, unauthorized
}

@MainActor
final class MirrorLiveTransport: MirrorTransport {
  private let dial: MirrorLocalDialer
  private let isCurrentOwner: @Sendable (Int) -> Bool
  private let hello: MirrorNegotiatedHello
  private let pictureSink: MirrorLivePictureSink?
  private let openTimeout: Duration
  private let writeTimeout: Duration
  /// One dedicated Terminal link: only its catalog, goodbye and kind 210
  /// frames are delivered. Ordinary Mirror links keep picture filtering.
  private let terminalMode: Bool

  init(
    dial: @escaping MirrorLocalDialer, hello: MirrorNegotiatedHello,
    pictureSink: MirrorLivePictureSink? = nil, isCurrentOwner: @escaping @Sendable (Int) -> Bool = { _ in true },
    terminalMode: Bool = false,
    openTimeout: Duration = .seconds(8), writeTimeout: Duration = .seconds(3)
  ) {
    self.dial = dial
    self.hello = hello
    self.isCurrentOwner = isCurrentOwner
    self.pictureSink = pictureSink
    self.terminalMode = terminalMode
    self.openTimeout = openTimeout
    self.writeTimeout = writeTimeout
  }

  func open(
    macId: String, selection: MirrorHomeSelection? = nil, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    try await open(
      macId: macId, selection: selection, owner: owner, helloCommit: nil,
      onMessage: onMessage, onClose: onClose)
  }

  /// `helloCommit` replaces the default owner check with the caller's exact
  /// commit gate, so the final validity check and the Hello handoff are one
  /// step against retirement.
  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int, helloCommit: MirrorWriteCommit?,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink {
    let payload = try JSONEncoder().encode(hello)
    let deadline = ContinuousClock.now.advanced(by: openTimeout)
    let attempt = MirrorLiveDialAttempt()
    let isCurrent: @Sendable () -> Bool = { [isCurrentOwner] in isCurrentOwner(owner) }
    let connection = try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await attempt.open(dial, macId: macId, selection: selection, deadline: deadline, isCurrent: isCurrent)
    } onCancel: {
      Task { @MainActor in attempt.finish(.failure(CancellationError())) }
    }
    let link = MirrorLiveSocket(
      connection: connection, owner: owner, writeTimeout: writeTimeout,
      pictureSink: pictureSink, terminalMode: terminalMode, onMessage: onMessage, onClose: onClose)
    do {
      let commit: MirrorWriteCommit = helloCommit ?? { write in
        guard isCurrent(), connection.isCurrent() else { return false }
        write()
        return true
      }
      try await link.sendHello(payload, deadline: deadline, commit: commit)
      try Task.checkCancellation()
      guard isCurrent(), connection.isCurrent() else { throw MirrorLiveTransportError.unauthorized }
      link.startReading()
      return link
    } catch {
      await link.close()
      throw error
    }
  }
}

@MainActor
private final class MirrorLiveDialAttempt {
  private var continuation: CheckedContinuation<MirrorAuthenticatedConnection, Error>?
  private var worker: Task<Void, Never>?
  private var timer: Task<Void, Never>?

  func open(
    _ dial: @escaping MirrorLocalDialer, macId: String, selection: MirrorHomeSelection?, deadline: ContinuousClock.Instant,
    isCurrent: @escaping @Sendable () -> Bool
  ) async throws -> MirrorAuthenticatedConnection {
    try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      worker = Task {
        do { finish(.success(try await dial(macId, selection, deadline, isCurrent))) }
        catch { finish(.failure(error)) }
      }
      timer = Task {
        do { try await Task.sleep(until: deadline, clock: .continuous) }
        catch { return }
        finish(.failure(MirrorLiveTransportError.timeout))
      }
    }
  }

  func finish(_ result: Result<MirrorAuthenticatedConnection, Error>) {
    guard let continuation else {
      if case let .success(connection) = result { connection.close() }
      return
    }
    self.continuation = nil
    worker?.cancel()
    worker = nil
    timer?.cancel()
    timer = nil
    continuation.resume(with: result)
  }
}

@MainActor
private final class MirrorLiveSocket: MirrorLink {
  private final class WriteCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
      lock.withLock { cancelled = true }
    }
  }

  private struct Write {
    let id: UUID
    let cancellation: WriteCancellation
    let bytes: Data
    let commit: MirrorWriteCommit
    let deadline: ContinuousClock.Instant
    let completion: CheckedContinuation<Void, Error>
  }

  private struct Goodbye: Decodable {
    let reason: String
    let message: String?
    let reconnect: Bool?
  }

  private static let headerLength = 14
  private static let maxClientPayload = 1 << 20

  private let authenticated: MirrorAuthenticatedConnection
  private var connection: NWConnection { authenticated.connection }
  private let owner: Int
  private let writeTimeout: Duration
  private let pictureSink: MirrorLivePictureSink?
  private let terminalMode: Bool
  private let onMessage: @MainActor (MirrorInbound) -> Void
  private let onClose: @MainActor (MirrorGoodbye) -> Void
  private var active: Write?
  private var queued: Write?
  private var timer: Task<Void, Never>?
  private var reading = false
  private var closed = false

  init(
    connection: MirrorAuthenticatedConnection, owner: Int, writeTimeout: Duration,
    pictureSink: MirrorLivePictureSink?, terminalMode: Bool,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) {
    self.authenticated = connection
    self.owner = owner
    self.writeTimeout = writeTimeout
    self.pictureSink = pictureSink
    self.terminalMode = terminalMode
    self.onMessage = onMessage
    self.onClose = onClose
  }

  func sendHello(
    _ payload: Data, deadline: ContinuousClock.Instant, commit: @escaping MirrorWriteCommit
  ) async throws {
    try await write(kind: .hello, payload: payload, deadline: deadline, commit: commit)
  }

  func startReading() {
    reading = true
    readHeader()
  }

  func send(kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit)
    async throws
  {
    guard reading, kind != .hello else { throw MirrorLiveTransportError.invalidPacket }
    try await write(
      kind: kind, payload: payload ?? Data(), deadline: .now.advanced(by: writeTimeout),
      commit: commit)
  }

  private func write(
    kind: MirrorWireKind, payload: Data, deadline: ContinuousClock.Instant,
    commit: @escaping MirrorWriteCommit
  ) async throws {
    let id = UUID()
    let cancellation = WriteCancellation()
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      guard !closed else { throw MirrorLiveTransportError.closed }
      guard queued == nil else { throw MirrorLiveTransportError.busy }
      guard payload.count <= Self.maxClientPayload else { throw MirrorLiveTransportError.invalidPacket }
      var header = [UInt8](repeating: 0, count: Self.headerLength)
      header[0] = UInt8(kind.rawValue)
      for index in 10..<14 {
        header[index] = UInt8(truncatingIfNeeded: payload.count >> ((13 - index) * 8))
      }
      var packet = Data(header)
      packet.append(payload)
      try await withCheckedThrowingContinuation { continuation in
        queued = Write(
          id: id, cancellation: cancellation, bytes: packet,
          commit: commit, deadline: deadline, completion: continuation)
        advanceWriter()
      }
    } onCancel: {
      cancellation.cancel()
      Task { @MainActor [weak self] in self?.cancelWrite(id) }
    }
  }

  private func advanceWriter() {
    guard active == nil, let next = queued else { return }
    queued = nil
    guard !next.cancellation.isCancelled else {
      next.completion.resume(throwing: CancellationError())
      return
    }
    guard ContinuousClock.now < next.deadline else {
      next.completion.resume(throwing: MirrorLiveTransportError.timeout)
      return
    }
    guard authenticated.isCurrent(), case .ready = connection.state else {
      next.completion.resume(throwing: MirrorLiveTransportError.closed)
      fail()
      return
    }
    let id = next.id
    let deadline = next.deadline
    var handedOff = false
    guard next.commit({
      active = next
      guard !next.cancellation.isCancelled, ContinuousClock.now < deadline else { return }
      handedOff = true
      connection.send(content: next.bytes, completion: .contentProcessed { [weak self] error in
        Task { @MainActor in self?.writeFinished(id, error: error) }
      })
    }) else {
      next.completion.resume(throwing: MirrorLiveTransportError.unauthorized)
      return
    }
    if !handedOff {
      fail(next.cancellation.isCancelled ? CancellationError() : MirrorLiveTransportError.timeout)
      return
    }
    timer = Task { [weak self] in
      do { try await Task.sleep(until: deadline, clock: .continuous) }
      catch { return }
      self?.writeFinished(id, error: MirrorLiveTransportError.timeout)
    }
  }

  private func writeFinished(_ id: UUID, error: Error?) {
    guard let active, active.id == id else { return }
    if let error {
      fail(error)
      return
    }
    if active.cancellation.isCancelled {
      fail(CancellationError())
      return
    }
    // The timeout also applies when its task and the completion become runnable together.
    guard ContinuousClock.now < active.deadline else {
      fail(MirrorLiveTransportError.timeout)
      return
    }
    timer?.cancel()
    timer = nil
    self.active = nil
    active.completion.resume()
    advanceWriter()
  }

  private func cancelWrite(_ id: UUID) {
    if active?.id == id {
      fail(CancellationError())
    } else if let queued, queued.id == id {
      self.queued = nil
      queued.completion.resume(throwing: CancellationError())
    }
  }

  func close() async {
    _ = terminate(MirrorLiveTransportError.closed)
  }

  private func fail(_ error: Error = MirrorLiveTransportError.closed, goodbye: MirrorGoodbye? = nil) {
    if terminate(error), reading {
      onClose(goodbye ?? MirrorGoodbye(message: nil, mayReconnect: false, transportLost: true))
    }
  }

  private func terminate(_ error: Error) -> Bool {
    guard !closed else { return false }
    closed = true
    authenticated.close()
    timer?.cancel()
    timer = nil
    active?.completion.resume(throwing: error)
    queued?.completion.resume(throwing: error)
    active = nil
    queued = nil
    return true
  }

  private func readHeader() {
    read(Self.headerLength, atBoundary: true) { [weak self] data, end in
      guard let self else { return }
      let bytes = [UInt8](data)
      let kind = MirrorWireKind(rawValue: Int(bytes[0]))
      let length = bytes[10..<14].reduce(0) { ($0 << 8) | Int($1) }
      let cap: Int
      switch bytes[0] {
      case 1: cap = 32 << 20
      case 32: cap = 12 << 20
      case 209: cap = 45 + (64 << 10)
      case 210: cap = 37 + 4096 // MacTerminal.Frame header plus its maximum chunk
      default: cap = 4 << 20
      }
      guard length <= cap, !end || length == 0 else {
        fail(MirrorLiveTransportError.invalidPacket)
        return
      }

      let media = !terminalMode && (kind == .parameterSets || kind == .frame)
      let grant = media ? pictureSink?.grant(owner) : nil
      guard HomeTerminalDelivery.admits(
        wireKind: Int(bytes[0]), terminalMode: terminalMode, pictureGranted: grant?.owner == owner)
      else {
        if terminalMode {
          // A dedicated Terminal link takes exactly its own traffic: a stray
          // picture, setting or grant is a protocol change, not something to skip.
          fail(MirrorLiveTransportError.invalidPacket)
        } else {
          discard(length, end: end)
        }
        return
      }
      if terminalMode, kind == .terminalSession, length < HomeTerminalLimits.frameHeaderBytes {
        fail(MirrorLiveTransportError.invalidPacket)
        return
      }
      let deliver: @MainActor (Data, Bool) -> Void = { [weak self] payload, ended in
        self?.deliver(kind, payload: payload, isKeyframe: bytes[9] == 1, grant: grant, end: ended)
      }
      if length == 0 { deliver(Data(), end) }
      else { read(length, completion: deliver) }
    }
  }

  private func read(
    _ count: Int, atBoundary: Bool = false, completion: @escaping @MainActor (Data, Bool) -> Void
  ) {
    guard !closed else { return }
    // A TCP receive with min == max only returns short on completion or error.
    connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, end, error in
      Task { @MainActor in
        guard let self, !self.closed else { return }
        if let error {
          self.fail(error)
          return
        }
        guard let data, data.count == count else {
          self.fail(end && (data?.isEmpty ?? true) && atBoundary
            ? MirrorLiveTransportError.closed : MirrorLiveTransportError.invalidPacket)
          return
        }
        completion(data, end)
      }
    }
  }

  private func discard(_ remaining: Int, end: Bool) {
    if end { fail(); return }
    if remaining == 0 { readHeader(); return }
    let count = min(remaining, 64 << 10)
    read(count) { [weak self] _, ended in
      guard let self else { return }
      if ended && count != remaining { fail(MirrorLiveTransportError.invalidPacket) }
      else { discard(remaining - count, end: ended) }
    }
  }

  private func deliver(
    _ kind: MirrorWireKind?, payload: Data, isKeyframe: Bool,
    grant: MirrorSession.PictureGrant?, end: Bool
  ) {
    guard let kind, !closed else { return }
    if kind == .goodbye {
      let goodbye = try? JSONDecoder().decode(Goodbye.self, from: payload)
      if goodbye?.reason == "removed" { authenticated.removed() }
      fail(goodbye: MirrorGoodbye(
        message: goodbye?.message, mayReconnect: goodbye?.reconnect ?? false, transportLost: false))
      return
    }
    guard authenticated.isCurrent() else { fail(MirrorLiveTransportError.unauthorized); return }
    let inbound = MirrorInbound(owner: owner, kind: kind, payload: payload, isKeyframe: isKeyframe)
    if let grant {
      pictureSink?.accept(MirrorLivePicture(grant: grant, inbound: inbound))
    } else {
      onMessage(inbound)
    }
    if end { fail() }
    else { readHeader() }
  }
}
