import Foundation

@MainActor
final class MirrorSession {
  enum Connection: Equatable {
    case idle
    case connecting(macId: String)
    case connected(macId: String, macName: String, route: String)
    case reconnecting(macId: String, attempt: Int)
    case closed(macId: String, reason: String, message: String?, willRetry: Bool)
  }

  enum Share: Equatable {
    case none
    case starting(target: String)
    case sharingScreen(picture: MirrorGeometry.Size)
    case sharingWindow(app: String, title: String, picture: MirrorGeometry.Size)
    case switching
    case ended(reason: String)
  }

  struct Sources: Equatable {
    var screenOffered = false
    var displayId: String?
    var displays: [MirrorMirrorGrant.Display] = []
    var canControl = false
    var inputPaused = false
    var windowOffered = false
  }

  var connection: Connection = .idle {
    didSet { if connection != oldValue { onConnection?(connection) } }
  }
  var share: Share = .none {
    didSet { if share != oldValue { onShare?(share) } }
  }
  var sources = Sources() {
    didSet { if sources != oldValue { onSources?(sources) } }
  }

  var onConnection: ((Connection) -> Void)?
  var onShare: ((Share) -> Void)?
  var onSources: ((Sources) -> Void)?
  var onFirstFrame: ((Int, MirrorGeometry.Size, AppShareMirrorView.ShareTarget) -> Void)?
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Void)?
  var onShareEnded: (() -> Void)?

  var onCapturePointerRelease: (() -> Data?)?
  private(set) var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?
  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder

  struct PictureGrant: Equatable {
    let owner: Int
    let generation: Int
    let scope: String
  }

  private struct PendingShare {
    let id: UUID
    let generation: Int
    let target: String
    let request: MirrorViewerModeRequest?
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
    let timeout: Task<Void, Never>
    var sent = false
    var grant: PictureGrant?
  }

  private struct PendingRegrant {
    let id: UUID
    let request: MirrorViewerModeRequest
    let picture: PictureGrant
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
    let timeout: Task<Void, Never>
    var sent = false
  }

  private var connectEpoch = 0
  private var closing = false
  private var link: (any MirrorLink)?
  private var transportTurn: Task<Result<[String: String], MirrorModuleError>, Never>?
  private var wireTurn: Task<Void, Never>?
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare?
  private var pendingRegrant: PendingRegrant?
  private var runningPicture: PictureGrant?
  private var pictureSequence: UInt64?
  private var windowList: MirrorWindowList?
  private var reservedGeneration: String?
  private var pane = MirrorGeometry.Size.zero
  private var localCursor = true
  private var fps = 60

  init(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
    self.decoder = decoder
  }

  func connect(macId: String, macName: String) async throws -> [String: String] {
    guard let transport else { throw MirrorModuleError.notConnected }
    connectEpoch += 1
    let owner = connectEpoch
    closing = false
    _ = retireConnection(error: .cancelled)
    connection = .connecting(macId: macId)
    let previous = transportTurn
    let turn = Task { @MainActor in
      _ = await previous?.value
      return await self.open(transport, owner: owner, macId: macId, macName: macName)
    }
    transportTurn = turn
    return try await turn.value.get()
  }

  private func open(
    _ transport: any MirrorTransport, owner: Int, macId: String, macName: String
  ) async -> Result<[String: String], MirrorModuleError> {
    guard connectEpoch == owner else { return .failure(.superseded) }
    do {
      let opened = try await transport.open(
        macId: macId, owner: owner,
        onMessage: { [weak self] inbound in
          guard inbound.owner == owner else { return }
          self?.receive(inbound)
        },
        onClose: { [weak self] goodbye in
          _ = self?.closeConnection(expectedEpoch: owner, reason: "networkLost", message: goodbye.message)
        })
      guard connectEpoch == owner else {
        await opened.close()
        return .failure(.superseded)
      }
      link = opened
      connection = .connected(macId: macId, macName: macName, route: "nearby")
      return .success(["macId": macId, "macName": macName])
    } catch {
      guard connectEpoch == owner else { return .failure(.superseded) }
      connectEpoch += 1
      _ = retireConnection(error: .timeout)
      connection = .closed(macId: macId, reason: "timeout", message: nil, willRetry: false)
      return .failure(error as? MirrorModuleError ?? .timeout)
    }
  }

  func disconnect(expectedEpoch: Int? = nil) async {
    await closeConnection(expectedEpoch: expectedEpoch, reason: "userDisconnected")?.value
  }

  func stopSharing(expectedEpoch: Int? = nil) async {
    guard pendingShare != nil || runningPicture != nil else { return }
    await closeConnection(expectedEpoch: expectedEpoch, reason: "userDisconnected")?.value
  }

  @discardableResult
  private func closeConnection(
    expectedEpoch: Int?, reason: String, message: String? = nil,
    error: MirrorModuleError = .cancelled
  ) -> Task<Void, Never>? {
    guard !closing, expectedEpoch == nil || connectEpoch == expectedEpoch else { return nil }
    let macId: String
    switch connection {
    case let .connecting(id), let .connected(id, _, _), let .reconnecting(id, _): macId = id
    case .idle, .closed: return nil
    }
    connectEpoch += 1
    let owner = connectEpoch
    closing = true
    let close = retireConnection(error: error)
    return Task { @MainActor in
      await close?.value
      guard self.connectEpoch == owner else { return }
      self.closing = false
      self.connection = .closed(macId: macId, reason: reason, message: message, willRetry: false)
    }
  }

  /// Claim the old link and invalidate its writes in the same actor turn.
  /// The unstructured close outlives a cancelled caller or deadline task.
  private func retireConnection(error: MirrorModuleError) -> Task<Void, Never>? {
    let owned = link
    link = nil
    wireTurn = nil
    windowList = nil
    reservedGeneration = nil
    let hadPicture = lastFrame != nil
    runningPicture = nil
    lastFrame = nil
    pictureSequence = nil
    share = .none
    sources = Sources()
    settleShare(error)
    settleRegrant(error)
    _ = onCapturePointerRelease?()
    if hadPicture { onShareEnded?() }
    return owned.map { owned in Task { @MainActor in await owned.close() } }
  }

  private func receive(_ inbound: MirrorInbound) {
    guard inbound.kind == .windowList, connectEpoch == inbound.owner else { return }
    let list = try? JSONDecoder().decode(MirrorWindowList.self, from: inbound.payload)
    let eligibility = list.map(mirrorEligibility) ?? MirrorEligibility()
    let modes = list?.viewerModes
    let hasNegotiatedShare = runningPicture != nil || pendingShare?.request != nil
    if eligibility.share == .none || (hasNegotiatedShare && eligibility.share != .viewerMode) {
      windowList = nil
      reservedGeneration = nil
      if pendingShare != nil || runningPicture != nil {
        closeConnection(expectedEpoch: inbound.owner, reason: "refused", error: .notOffered)
      } else {
        sources = Sources()
      }
      return
    }
    windowList = list
    if modes?.generation != reservedGeneration { reservedGeneration = nil }
    if let modes {
      applyHostState(modes, owner: inbound.owner)
    }
    guard connectEpoch == inbound.owner else { return }
    sources = Sources(
      screenOffered: true, displayId: eligibility.displayId, displays: eligibility.displays,
      canControl: eligibility.canControl, inputPaused: eligibility.inputPaused,
      windowOffered: eligibility.windowOffered)
  }

  private func applyHostState(_ modes: MirrorViewerModeState, owner: Int) {
    let mirror = modes.active == "mirror" ? modes.mirror : nil
    if let pending = pendingShare, let request = pending.request, pending.sent,
      ContinuousClock.now < pending.deadline, modes.generation != request.generation
    {
      if let mirror, matches(mirror, request: request) {
        if let grant = pending.grant, mirror.pictureScope != grant.scope {
          closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
          return
        }
        pendingShare?.grant = mirror.pictureScope.map {
          PictureGrant(owner: owner, generation: pending.generation, scope: $0)
        }
      } else if modes.note != nil {
        if mirror != nil, runningPicture == nil || mirror?.pictureScope != runningPicture?.scope {
          closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
          return
        }
        settleShare(.notOffered)
        if runningPicture == nil { share = .none }
      } else if pending.grant != nil {
        closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
        return
      }
    }
    if let pending = pendingRegrant, pending.sent, pending.picture == runningPicture,
      ContinuousClock.now < pending.deadline, modes.generation != pending.request.generation
    {
      if let mirror, mirror.pictureScope == pending.picture.scope, matches(mirror, request: pending.request) {
        settleRegrant(nil)
      } else if modes.note != nil {
        settleRegrant(.notOffered)
      }
    }
    if let runningPicture, mirror?.pictureScope != runningPicture.scope, pendingShare == nil {
      closeConnection(expectedEpoch: owner, reason: "refused", error: .notOffered)
    }
  }

  private func matches(_ mirror: MirrorMirrorGrant, request: MirrorViewerModeRequest) -> Bool {
    (request.display == nil || request.display == mirror.display)
      && (request.control == (mirror.controlScope != nil))
  }

  func shareScreen(displayId: String?, control: Bool? = nil) async throws {
    try await performShareOperation { id, continuation in
      guard link != nil else { throw MirrorModuleError.notConnected }
      guard let list = windowList else { throw MirrorModuleError.notOffered }
      switch mirrorEligibility(list).share {
      case .none:
        throw MirrorModuleError.notOffered
      case .legacyDesktop:
        guard displayId == nil, control != true else { throw MirrorModuleError.notOffered }
        beginShare(id, target: "screen", kind: .selectSource, payload: MirrorStreamSource.desktop.payload(),
          continuation: continuation)
      case .viewerMode:
        guard let request = mirrorViewerModeRequest(windowList: list, displayId: displayId, control: control ?? false),
          let payload = try? JSONEncoder().encode(request),
          reservedGeneration != request.generation
        else { throw MirrorModuleError.notOffered }
        if let picture = runningPicture, let modes = list.viewerModes, modes.active == "mirror",
          let mirror = modes.mirror, mirror.pictureScope == picture.scope, request.display == mirror.display
        {
          guard pendingShare == nil, pendingRegrant == nil else { throw MirrorModuleError.notOffered }
          reservedGeneration = request.generation
          beginRegrant(id, request: request, picture: picture, payload: payload, continuation: continuation)
        } else {
          reservedGeneration = request.generation
          beginShare(id, target: "screen", kind: .viewerModeRequest, payload: payload,
            request: request, continuation: continuation)
        }
      }
    }
  }

  func shareWindow(offerId: String, choiceId: String) async throws {
    try await shareWindow(kind: .windowPicker)
  }

  func shareWindowId(_ windowId: Int) async throws {
    try await shareWindow(kind: .selectSource)
  }

  private func shareWindow(kind: MirrorWireKind) async throws {
    try await performShareOperation { id, continuation in
      guard link != nil else { throw MirrorModuleError.notConnected }
      beginShare(id, target: "window", kind: kind, payload: nil, continuation: continuation)
    }
  }

  private func performShareOperation(
    _ admit: (UUID, CheckedContinuation<Void, Error>) throws -> Void
  ) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        do { try admit(id, continuation) }
        catch { continuation.resume(throwing: error) }
      }
    } onCancel: {
      Task { @MainActor in self.cancelOperation(id) }
    }
  }

  private func cancelOperation(_ id: UUID) {
    if pendingShare?.id == id {
      closeConnection(expectedEpoch: connectEpoch, reason: "userDisconnected")
    } else if pendingRegrant?.id == id {
      settleRegrant(.cancelled)
    }
  }

  private func beginShare(
    _ id: UUID, target: String, kind: MirrorWireKind, payload: Data?,
    request: MirrorViewerModeRequest? = nil, continuation: CheckedContinuation<Void, Error>
  ) {
    settleRegrant(.superseded)
    settleShare(.superseded)
    shareGeneration += 1
    let owner = connectEpoch
    let deadline = ContinuousClock.now + .seconds(10)
    let timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      guard let self, self.pendingShare?.id == id else { return }
      self.closeConnection(expectedEpoch: owner, reason: "timeout", error: .timeout)
    }
    pendingShare = PendingShare(
      id: id, generation: shareGeneration, target: target, request: request,
      deadline: deadline, continuation: continuation, timeout: timeout)
    if runningPicture == nil { share = .starting(target: target) }
    enqueueWrite(kind, payload: payload, authorize: { session, committing in
      guard let pending = session.pendingShare, pending.id == id, !pending.sent,
        ContinuousClock.now < pending.deadline,
        pending.request == nil || pending.request?.generation == session.windowList?.viewerModes?.generation
      else { return false }
      if kind == .selectSource, target == "screen",
        session.windowList.map(mirrorEligibility)?.share != .legacyDesktop { return false }
      if committing { session.pendingShare?.sent = true }
      return true
    }, onFailure: { session in
      guard session.pendingShare?.id == id else { return }
      session.closeConnection(expectedEpoch: owner, reason: "timeout", error: .timeout)
    })
  }

  private func beginRegrant(
    _ id: UUID, request: MirrorViewerModeRequest, picture: PictureGrant, payload: Data,
    continuation: CheckedContinuation<Void, Error>
  ) {
    let deadline = ContinuousClock.now + .seconds(10)
    let timeout = Task { @MainActor [weak self] in
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      guard let self, self.pendingRegrant?.id == id else { return }
      self.settleRegrant(.timeout)
    }
    pendingRegrant = PendingRegrant(
      id: id, request: request, picture: picture,
      deadline: deadline, continuation: continuation, timeout: timeout)
    enqueueWrite(.viewerModeRequest, payload: payload, authorize: { session, committing in
      guard let pending = session.pendingRegrant, pending.id == id, !pending.sent,
        pending.picture == session.runningPicture, ContinuousClock.now < pending.deadline,
        pending.request.generation == session.windowList?.viewerModes?.generation
      else { return false }
      if committing { session.pendingRegrant?.sent = true }
      return true
    })
  }

  private func settleShare(_ error: MirrorModuleError?) {
    guard let pending = pendingShare else { return }
    pendingShare = nil
    pending.timeout.cancel()
    if let error { pending.continuation.resume(throwing: error) }
    else { pending.continuation.resume() }
  }

  private func settleRegrant(_ error: MirrorModuleError?) {
    guard let pending = pendingRegrant else { return }
    pendingRegrant = nil
    if !pending.sent, reservedGeneration == pending.request.generation { reservedGeneration = nil }
    pending.timeout.cancel()
    if let error { pending.continuation.resume(throwing: error) }
    else { pending.continuation.resume() }
  }

  private func enqueueWrite(
    _ kind: MirrorWireKind, payload: Data?, authorize: @escaping (MirrorSession, _ committing: Bool) -> Bool,
    onFailure: ((MirrorSession) -> Void)? = nil
  ) {
    guard let owned = link else { return }
    let owner = connectEpoch
    let previous = wireTurn
    wireTurn = Task { @MainActor [weak self] in
      await previous?.value
      guard let self, self.connectEpoch == owner, self.link === owned, authorize(self, false) else { return }
      do {
        try await owned.send(kind: kind, payload: payload) { [weak self] in
          guard let self, self.connectEpoch == owner, self.link === owned else { return false }
          return authorize(self, true)
        }
      } catch {
        onFailure?(self)
      }
    }
  }

  /// The adapter may tag new media only with a grant from this owner; the
  /// surface acknowledges that exact tag after accepting a decoded pixel.
  func pictureGrant(owner: Int) -> PictureGrant? {
    guard owner == connectEpoch, link != nil,
      let modes = windowList?.viewerModes, modes.active == "mirror",
      let scope = modes.mirror?.pictureScope
    else { return nil }
    if let pendingShare {
      guard ContinuousClock.now < pendingShare.deadline, pendingShare.grant?.scope == scope else { return nil }
      return pendingShare.grant
    }
    return runningPicture?.scope == scope ? runningPicture : nil
  }

  func surfaceAccepted(_ grant: PictureGrant, sequence: UInt64, size: MirrorGeometry.Size) {
    guard pictureGrant(owner: grant.owner) == grant,
      size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0
    else { return }
    if let pending = pendingShare {
      let target: AppShareMirrorView.ShareTarget = pending.target == "window" ? .window : .screen
      let id = frameId
      frameId += 1
      runningPicture = grant
      pictureSequence = sequence
      lastFrame = (id, size, target)
      share = target == .window ? .sharingWindow(app: "", title: "", picture: size) : .sharingScreen(picture: size)
      settleShare(nil)
      onFirstFrame?(id, size, target)
    } else if let last = lastFrame, let pictureSequence, sequence > pictureSequence {
      self.pictureSequence = sequence
      guard last.size != size else { return }
      lastFrame = (last.id, size, last.target)
      share = last.target == .window ? .sharingWindow(app: "", title: "", picture: size) : .sharingScreen(picture: size)
      onPictureSizeChanged?(last.id, size)
    }
  }

  func paneDidChange(_ pane: MirrorGeometry.Size, fps: Int, localCursor: Bool) {
    let changed = pane != self.pane || fps != self.fps || localCursor != self.localCursor
    self.pane = pane
    self.fps = fps
    self.localCursor = localCursor
    guard changed, pendingShare == nil, let picture = runningPicture,
      let message = mirrorViewportMessage(pane: pane, localCursor: localCursor, fps: fps),
      let payload = try? JSONEncoder().encode(message)
    else { return }
    enqueueWrite(.viewport, payload: payload, authorize: { session, _ in
      session.pendingShare == nil && session.pictureGrant(owner: picture.owner) == picture
    })
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  func sendInput(_ payload: Data?) {}
}

enum MirrorModuleError: Error {
  case notConnected
  case pairingRequired
  case macOffline
  case notOffered
  case offerExpired
  case noPicture
  case superseded
  case cancelled
  case timeout

  var code: String {
    switch self {
    case .notConnected: return "notConnected"
    case .pairingRequired: return "pairingRequired"
    case .macOffline: return "macOffline"
    case .notOffered: return "notOffered"
    case .offerExpired: return "offerExpired"
    case .noPicture: return "noPicture"
    case .superseded: return "superseded"
    case .cancelled: return "cancelled"
    case .timeout: return "timeout"
    }
  }

  var message: String {
    switch self {
    case .notConnected: return "Not connected to this Mac."
    case .pairingRequired: return "Pair with this Mac first."
    case .macOffline: return "This Mac is offline."
    case .notOffered: return "This Mac is not offering that."
    case .offerExpired: return "That list is no longer live."
    case .noPicture: return "There is no picture to zoom."
    case .superseded: return "A newer connect took its place."
    case .cancelled: return "Cancelled."
    case .timeout: return "The Mac did not answer in time."
    }
  }
}
