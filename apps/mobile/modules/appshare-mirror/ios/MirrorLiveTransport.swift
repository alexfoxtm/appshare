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

/// The Hello markers the Mac host reads before it registers Mirror field-focus
/// metadata: `scopedWindowSwitch`, `scopedFieldFocus`, `mirrorFieldFocus` and
/// `mirrorFieldTap`. They mirror the host's `ScopedWindowSwitch.generation`
/// (1), `ScopedFieldFocus.generation` (2) and `ScopedFieldTap.mirrorGeneration`
/// (1). Without them the host never sets `ViewerMirrorState.fieldTap`, so the
/// phone never tags a Mirror release and no kind 207 hint is ever answered.
enum MirrorFieldFocusHello {
  static let scopedWindowSwitch = 1
  static let scopedFieldFocus = 2
  static let mirrorFieldFocus = 1
  static let mirrorFieldTap = 1
}

struct MirrorNegotiatedHello: Encodable {
  var appVersion: String?
  var build: String?
  var protocolVersion: Int?
  var device: String?
  // A files-only link negotiates no viewer mode; Mirror and Terminal keep 1.
  var viewerModes: Int? = 1
  // Terminal omits both window and display-control negotiation.
  var singleWindow: Int? = 1
  var terminalConsent: Int? = nil
  var mirrorControlConsent: Int? = nil

  enum CodingKeys: String, CodingKey {
    case appVersion, build, device, viewerModes, singleWindow, terminalConsent, mirrorControlConsent
    case protocolVersion = "protocol"
    case scopedWindowSwitch, scopedFieldFocus, mirrorFieldFocus, mirrorFieldTap
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(appVersion, forKey: .appVersion)
    try container.encodeIfPresent(build, forKey: .build)
    try container.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
    try container.encodeIfPresent(device, forKey: .device)
    try container.encodeIfPresent(viewerModes, forKey: .viewerModes)
    try container.encodeIfPresent(singleWindow, forKey: .singleWindow)
    try container.encodeIfPresent(terminalConsent, forKey: .terminalConsent)
    try container.encodeIfPresent(mirrorControlConsent, forKey: .mirrorControlConsent)
    // Only the marked Mirror-control Hello may carry these; the host refuses
    // them on any other shape. Consent is what makes the grant (and so the
    // keyboard) possible, so the two are advertised together.
    guard mirrorControlConsent != nil else { return }
    try container.encode(MirrorFieldFocusHello.scopedWindowSwitch, forKey: .scopedWindowSwitch)
    try container.encode(MirrorFieldFocusHello.scopedFieldFocus, forKey: .scopedFieldFocus)
    try container.encode(MirrorFieldFocusHello.mirrorFieldFocus, forKey: .mirrorFieldFocus)
    try container.encode(MirrorFieldFocusHello.mirrorFieldTap, forKey: .mirrorFieldTap)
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
  /// A channel whose Hello is not the Mirror shape (files) hands its exact payload here.
  private let helloData: Data?
  private let pictureSink: MirrorLivePictureSink?
  private let openTimeout: Duration
  private let writeTimeout: Duration
  private let livenessTiming: MirrorRemoteLiveness.Timing
  /// One dedicated Terminal link: only its catalog, goodbye and kind 210
  /// frames are delivered. Ordinary Mirror links keep picture filtering.
  private let terminalMode: Bool
  /// One files link: its catalog, kind 209 upload replies and a goodbye; the
  /// rest is drained. It still pings, unlike Terminal.
  private let filesMode: Bool

  init(
    dial: @escaping MirrorLocalDialer, hello: MirrorNegotiatedHello, helloData: Data? = nil,
    pictureSink: MirrorLivePictureSink? = nil, isCurrentOwner: @escaping @Sendable (Int) -> Bool = { _ in true },
    terminalMode: Bool = false, filesMode: Bool = false,
    openTimeout: Duration = .seconds(8), writeTimeout: Duration = .seconds(3),
    livenessTiming: MirrorRemoteLiveness.Timing = .init()
  ) {
    self.dial = dial
    self.hello = hello
    self.helloData = helloData
    self.isCurrentOwner = isCurrentOwner
    self.pictureSink = pictureSink
    self.terminalMode = terminalMode
    self.filesMode = filesMode
    self.openTimeout = openTimeout
    self.writeTimeout = writeTimeout
    self.livenessTiming = livenessTiming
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
    let payload = try helloData ?? JSONEncoder().encode(hello)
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
      livenessTiming: livenessTiming,
      pictureSink: pictureSink, terminalMode: terminalMode, filesMode: filesMode,
      onMessage: onMessage, onClose: onClose)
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
private final class MirrorLiveSocket: MirrorLink, MirrorRoundTripLink {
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
  private let livenessTiming: MirrorRemoteLiveness.Timing
  private let pictureSink: MirrorLivePictureSink?
  private let terminalMode: Bool
  private let filesMode: Bool
  private let onMessage: @MainActor (MirrorInbound) -> Void
  private let onClose: @MainActor (MirrorGoodbye) -> Void
  private var active: Write?
  private var queued: Write?
  private var timer: Task<Void, Never>?
  private var probeInFlight = false
  private var probeTask: Task<Void, Never>?
  /// The slow-link rule's feed: each matched round trip, on the reader.
  var onRoundTrip: ((_ at: Int, _ rttMillis: Int) -> Void)?
  private var liveness: MirrorRemoteLiveness
  private var reading = false
  private var closed = false

  init(
    connection: MirrorAuthenticatedConnection, owner: Int, writeTimeout: Duration,
    livenessTiming: MirrorRemoteLiveness.Timing,
    pictureSink: MirrorLivePictureSink?, terminalMode: Bool, filesMode: Bool,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) {
    self.authenticated = connection
    self.owner = owner
    self.writeTimeout = writeTimeout
    self.livenessTiming = livenessTiming
    self.liveness = MirrorRemoteLiveness(now: Self.monotonicNow, timing: livenessTiming)
    self.pictureSink = pictureSink
    self.terminalMode = terminalMode
    self.filesMode = filesMode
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
    // Dedicated Terminal hosts revoke the connection on any ping.
    if !terminalMode { startProbing() }
  }

  private static var monotonicNow: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private func startProbing() {
    probeTask?.cancel()
    probeTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let interval = self?.livenessTiming.pingInterval else { return }
        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        await self.probe()
      }
    }
  }

  private func probe() async {
    guard reading, !closed else { return }
    let now = Self.monotonicNow
    guard !liveness.isLost(at: now) else {
      fail(MirrorLiveTransportError.timeout)
      return
    }
    // Keep one probe outside the application queue so a ping cannot take its last slot.
    guard !probeInFlight, authenticated.isCurrent(), case .ready = connection.state else { return }
    probeInFlight = true
    let payload = liveness.ping(at: now)
    connection.send(
      content: Self.packet(kind: .ping, payload: payload),
      completion: .contentProcessed { [weak self] error in
        Task { @MainActor in
          guard let self, !self.closed else { return }
          self.probeInFlight = false
          if let error { self.fail(error) }
        }
      })
  }

  func send(kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit)
    async throws
  {
    guard reading, kind != .hello else { throw MirrorLiveTransportError.invalidPacket }
    try await write(
      kind: kind, payload: payload ?? Data(), deadline: .now.advanced(by: writeTimeout),
      commit: commit)
  }

  private static func packet(kind: MirrorWireKind, payload: Data) -> Data {
    var header = [UInt8](repeating: 0, count: headerLength)
    header[0] = UInt8(kind.rawValue)
    if kind == .microphone {
      let timestamp = Date().timeIntervalSince1970.bitPattern
      for index in 1...8 {
        header[index] = UInt8(truncatingIfNeeded: timestamp >> ((8 - index) * 8))
      }
    }
    for index in 10..<14 {
      header[index] = UInt8(truncatingIfNeeded: payload.count >> ((13 - index) * 8))
    }
    return Data(header) + payload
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
      let packet = Self.packet(kind: kind, payload: payload)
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
    probeTask?.cancel()
    probeTask = nil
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
      if !terminalMode, kind == .pong {
        guard length <= 64, !end || length == 0 else {
          self.fail(MirrorLiveTransportError.invalidPacket)
          return
        }
        if length == 0 {
          self.readHeader()
          return
        }
        self.read(length) { [weak self] payload, ended in
          guard let self else { return }
          let now = Self.monotonicNow
          if let rtt = self.liveness.pong(payload, at: now) {
            self.onRoundTrip?(Int(now * 1000), Int(rtt * 1000))
          }
          if ended {
            self.fail()
          } else {
            self.readHeader()
          }
        }
        return
      }
      let cap: Int
      switch bytes[0] {
      case 1: cap = 32 << 20
      case 32: cap = 12 << 20
      case 43: cap = 16 << 10
      case 207: cap = 512
      case 209: cap = 45 + (64 << 10)
      case 210: cap = 37 + 4096 // MacTerminal.Frame header plus its maximum chunk
      case 215: cap = 65_536 // one window icon: checked by the session before any use
      default: cap = 4 << 20
      }
      if bytes[0] == 215, length > cap, length <= 4 << 20, !terminalMode {
        // Artwork is optional: drain an oversized body instead of ending the
        // link, up to the ordinary packet limit.
        discard(length, end: end)
        return
      }
      guard length <= cap, !end || length == 0 else {
        fail(MirrorLiveTransportError.invalidPacket)
        return
      }

      let media = !terminalMode && (kind == .parameterSets || kind == .frame)
      let grant = media ? pictureSink?.grant(owner) : nil
      guard HomeTerminalDelivery.admits(
        wireKind: Int(bytes[0]), terminalMode: terminalMode, filesMode: filesMode,
        pictureGranted: grant?.owner == owner)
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

  /// Reads exactly `count` bytes in bounded pieces. Every piece stamps
  /// liveness: one large frame on a slow path is progress, not silence, and
  /// a receive that only returns on the whole frame would hide that.
  private func read(
    _ count: Int, atBoundary: Bool = false, completion: @escaping @MainActor (Data, Bool) -> Void
  ) {
    read(count, into: MirrorReadBuffer(capacity: count), atBoundary: atBoundary, completion: completion)
  }

  private func read(
    _ count: Int, into buffer: MirrorReadBuffer, atBoundary: Bool,
    completion: @escaping @MainActor (Data, Bool) -> Void
  ) {
    guard !closed else { return }
    let want = min(count - buffer.count, 64 << 10)
    connection.receive(minimumIncompleteLength: 1, maximumLength: want) { [weak self] data, _, end, error in
      Task { @MainActor in
        guard let self, !self.closed else { return }
        if let error {
          self.fail(error)
          return
        }
        if let data, !data.isEmpty {
          self.liveness.received(at: Self.monotonicNow)
          buffer.append(data)
        }
        if buffer.count == count {
          completion(buffer.data, end)
          return
        }
        guard !end else {
          self.fail(buffer.isEmpty && atBoundary
            ? MirrorLiveTransportError.closed : MirrorLiveTransportError.invalidPacket)
          return
        }
        self.read(count, into: buffer, atBoundary: atBoundary, completion: completion)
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
      let windowClosed = goodbye?.reason == "windowClosed"
      fail(goodbye: MirrorGoodbye(
        message: goodbye?.message, mayReconnect: !windowClosed && goodbye?.reconnect == true,
        windowClosed: windowClosed && authenticated.isCurrent(), hostReason: goodbye?.reason))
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

/// One frame's payload with a single owner. `Data` copies its whole storage on
/// mutation while any other reference is alive, and the receive chain kept the
/// partial buffer as a parameter while appending to a copy of it: 32 MiB in
/// 64 KiB pieces copied ~8 GiB. Reserving once and appending in place keeps one
/// storage buffer, so the same frame costs one linear pass.
@MainActor
private final class MirrorReadBuffer {
  private(set) var data: Data

  init(capacity: Int) {
    data = Data()
    data.reserveCapacity(capacity)
  }

  var count: Int { data.count }
  var isEmpty: Bool { data.isEmpty }

  func append(_ piece: Data) {
    data.append(piece)
  }
}
