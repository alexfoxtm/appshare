import Foundation

/// The module's session: one connection at a time (§4). Owns the connection
/// and share state machines, the transport and decoder seams, and the kind 9
/// sender. The view owns the zoom state and reports pane changes here; this
/// is the only place a kind 9 goes out, and only on a pane, frame-rate or
/// pointer-flag change — never from a zoom, pinch or pan (§6).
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
    var canControl = false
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

  /// The first frame of the live share, kept so a view that mounts onto a
  /// running share gets both events with no new frame needed (§4.4).
  var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?

  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder

  private var connectEpoch = 0
  private var shareGeneration = 0
  private var frameId = 0
  /// Serializes waiter completion and invalidation (§4.3). Every take,
  /// install and clear of the pending share happens under this lock, so a
  /// frame, a stop and a replacement cannot interleave.
  private let shareLock = NSLock()
  /// The share request waiting on its first drawn frame (§4.3).
  private var pendingShare: CheckedContinuation<Void, Error>?
  private var pendingShareGeneration = 0
  private var pane = MirrorGeometry.Size.zero
  private var localCursor = true
  private var fps = 60

  init(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
    self.decoder = decoder
  }

  // MARK: - Connection (§4.2)

  private func requireTransport() throws -> MirrorTransport {
    // A missing transport is a failure: nothing may report a Mac connected
    // without the transport confirming it.
    guard let transport else { throw MirrorModuleError.notConnected }
    return transport
  }

  func connect(macId: String, macName: String) async throws -> [String: String] {
    let transport = try requireTransport()
    connectEpoch += 1
    let epoch = connectEpoch
    connection = .connecting(macId: macId)
    try await transport.open(macId: macId)
    guard epoch == connectEpoch else {
      throw MirrorModuleError.superseded
    }
    // Published only after the transport confirms the connection.
    connection = .connected(macId: macId, macName: macName, route: "nearby")
    return ["macId": macId, "macName": macName]
  }

  func disconnect() async {
    connectEpoch += 1
    // Invalidate the generation, the cache and the view before teardown I/O,
    // so nothing that lands during the close can resurrect the old share.
    invalidateShare(MirrorModuleError.cancelled)
    await transport?.close()
    if case let .connected(macId, _, _) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    } else if case let .connecting(macId) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    } else if case let .reconnecting(macId, _) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    }
  }

  // MARK: - Sharing (§4.3)

  private func beginShare(target: String, send: @escaping (MirrorTransport) async throws -> Void) async throws {
    guard case .connected = connection else { throw MirrorModuleError.notConnected }
    let transport = try requireTransport()
    // The waiter is registered before the send, in the same critical
    // section that opens the generation: a frame that arrives inside the
    // send still finds its waiter. A late send never touches the waiter's
    // slot again — completion and invalidation both take it under the lock.
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      shareLock.lock()
      shareGeneration += 1
      let generation = shareGeneration
      let superseded = pendingShare
      pendingShare = continuation
      pendingShareGeneration = generation
      lastFrame = nil
      share = .starting(target: target)
      // The decoder callbacks capture this generation; callbacks from an
      // earlier share are discarded when they arrive.
      decoder.onFirstFrame = { [weak self] size in
        self?.didDrawFirstFrame(size, generation: generation)
      }
      decoder.onPictureSizeChanged = { [weak self] size in
        self?.didChangePictureSize(size, generation: generation)
      }
      shareLock.unlock()
      superseded?.resume(throwing: MirrorModuleError.superseded)
      onShareEnded?()
      Task {
        do {
          try await send(transport)
        } catch {
          // The send failed: reject that same waiter, unless a replacement
          // already took the slot.
          failPending(matching: generation, error: MirrorModuleError.timeout)
        }
      }
    }
  }

  func shareScreen(displayId: String?) async throws {
    // Kind 216 when the host offers mirror; kind 6 on a Mac with no
    // viewerModes (§7.1). The transport picks by the live window list.
    try await beginShare(target: "screen") { transport in
      try await transport.send(kind: .viewerModeRequest, payload: nil)
    }
  }

  func shareWindow(offerId: String, choiceId: String) async throws {
    try await beginShare(target: "window") { transport in
      try await transport.send(kind: .windowPicker, payload: nil)
    }
  }

  func shareWindowId(_ windowId: Int) async throws {
    try await beginShare(target: "window") { transport in
      try await transport.send(kind: .selectSource, payload: nil)
    }
  }

  func stopSharing() async {
    // Invalidate the generation, the cache and the view before teardown I/O.
    invalidateShare(MirrorModuleError.cancelled)
    if let transport = transport {
      try? await transport.send(kind: .selectSource, payload: nil)
    }
  }

  /// Drops the waiter, the decoder callbacks, the cached frame and the
  /// share state, and tells the view to clear. The transport I/O that
  /// follows cannot resurrect them.
  private func invalidateShare(_ error: Error) {
    shareLock.lock()
    shareGeneration += 1
    decoder.onFirstFrame = nil
    decoder.onPictureSizeChanged = nil
    let pending = pendingShare
    pendingShare = nil
    lastFrame = nil
    // Under the same lock: a replacement share cannot slip between the
    // invalidation and the stand-down.
    share = .none
    shareLock.unlock()
    pending?.resume(throwing: error)
    onShareEnded?()
  }

  /// Rejects the waiter only when it is still this generation's: a late
  /// send failure never touches its replacement's slot.
  private func failPending(matching generation: Int, error: Error) {
    shareLock.lock()
    guard pendingShareGeneration == generation, let pending = pendingShare else {
      shareLock.unlock()
      return
    }
    pendingShare = nil
    shareLock.unlock()
    pending.resume(throwing: error)
  }

  private func didDrawFirstFrame(_ size: MirrorGeometry.Size, generation: Int) {
    // Only the current generation completes its share; earlier shares were
    // stopped, disconnected or replaced. The waiter is taken under the same
    // lock that installs and invalidates it.
    shareLock.lock()
    guard generation == shareGeneration, case let .starting(target) = share else {
      shareLock.unlock()
      return
    }
    let viewTarget: AppShareMirrorView.ShareTarget = target == "window" ? .window : .screen
    let id = frameId
    frameId += 1
    lastFrame = (id, size, viewTarget)
    // The share state moves with the picture; emitted once via didSet.
    // Window labels come from the offer decode in a later round.
    share = target == "window"
      ? .sharingWindow(app: "", title: "", picture: size)
      : .sharingScreen(picture: size)
    let pending = pendingShareGeneration == generation ? pendingShare : nil
    pendingShare = nil
    shareLock.unlock()
    onFirstFrame?(id, size, viewTarget)
    pending?.resume()
  }

  private func didChangePictureSize(_ size: MirrorGeometry.Size, generation: Int) {
    // A later frame of the same share changed size: apply §5.5 through the
    // view, publish the new share size, and never replay readiness.
    shareLock.lock()
    guard generation == shareGeneration else {
      shareLock.unlock()
      return
    }
    switch share {
    case .sharingScreen:
      share = .sharingScreen(picture: size)
    case let .sharingWindow(app, title, _):
      share = .sharingWindow(app: app, title: title, picture: size)
    default:
      shareLock.unlock()
      return
    }
    let id = lastFrame?.id
    if let last = lastFrame {
      lastFrame = (last.id, size, last.target)
    }
    shareLock.unlock()
    if let id {
      onPictureSizeChanged?(id, size)
    }
  }

  // MARK: - Pane changes (§5.5, §6)

  /// The view's bounds changed. Sends kind 9 with the new pane — and nothing
  /// else. Zoom commands, pinches and pans never come through here.
  func paneDidChange(_ pane: MirrorGeometry.Size, fps: Int, localCursor: Bool) {
    let changed = pane != self.pane || fps != self.fps || localCursor != self.localCursor
    self.pane = pane
    self.fps = fps
    self.localCursor = localCursor
    guard changed, case .connected = connection else { return }
    guard let message = mirrorViewportMessage(pane: pane, localCursor: localCursor, fps: fps) else {
      return
    }
    let payload = try? JSONEncoder().encode(message)
    Task { try? await self.transport?.send(kind: .viewport, payload: payload) }
  }

  /// A touch aimed at the Mac, already mapped back through zoom and pan.
  func sendInput(_ payload: Data?) {
    guard case .connected = connection else { return }
    Task { try? await self.transport?.send(kind: .input, payload: payload) }
  }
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
