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

  struct Sources {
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
    didSet { onSources?(sources) }
  }

  var onConnection: ((Connection) -> Void)?
  var onShare: ((Share) -> Void)?
  var onSources: ((Sources) -> Void)?
  /// First frame of the current share, with the share's target (§4.4).
  var onFirstFrame: ((Int, MirrorGeometry.Size, AppShareMirrorView.ShareTarget) -> Void)?
  var onShareEnded: (() -> Void)?

  /// The first frame of the live share, kept so a view that mounts onto a
  /// running share gets both events with no new frame needed (§4.4).
  var lastFrame: (id: Int, size: MirrorGeometry.Size, target: AppShareMirrorView.ShareTarget)?
  private var frameId = 0

  var transport: MirrorTransport?
  let decoder: MirrorFrameDecoder

  private var connectEpoch = 0
  private var pane = MirrorGeometry.Size.zero
  private var localCursor = true
  private var fps = 60

  init(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
    self.decoder = decoder
    decoder.onFirstFrame = { [weak self] size in
      guard let self else { return }
      DispatchQueue.main.async { self.didDrawFirstFrame(size) }
    }
  }

  // MARK: - Connection (§4.2)

  func connect(macId: String, macName: String) async throws -> [String: String] {
    connectEpoch += 1
    let epoch = connectEpoch
    connection = .connecting(macId: macId)
    try await transport?.open(macId: macId)
    guard epoch == connectEpoch else {
      throw MirrorModuleError.superseded
    }
    connection = .connected(macId: macId, macName: macName, route: "nearby")
    return ["macId": macId, "macName": macName]
  }

  func disconnect() async {
    connectEpoch += 1
    await transport?.close()
    if case let .connected(macId, _, _) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    } else if case let .connecting(macId) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    } else if case let .reconnecting(macId, _) = connection {
      connection = .closed(macId: macId, reason: "userDisconnected", message: nil, willRetry: false)
    }
    share = .none
    lastFrame = nil
  }

  // MARK: - Sharing (§4.3)

  func shareScreen(displayId: String?) async throws {
    guard case .connected = connection else { throw MirrorModuleError.notConnected }
    share = .starting(target: "screen")
    // Kind 216 when the host offers mirror; kind 6 on a Mac with no
    // viewerModes (§7.1). The transport picks by the live window list.
    try await transport?.send(kind: .viewerModeRequest, payload: nil)
  }

  func shareWindow(offerId: String, choiceId: String) async throws {
    guard case .connected = connection else { throw MirrorModuleError.notConnected }
    share = .starting(target: "window")
    try await transport?.send(kind: .windowPicker, payload: nil)
  }

  func shareWindowId(_ windowId: Int) async throws {
    guard case .connected = connection else { throw MirrorModuleError.notConnected }
    share = .starting(target: "window")
    try await transport?.send(kind: .selectSource, payload: nil)
  }

  func stopSharing() async {
    try? await transport?.send(kind: .selectSource, payload: nil)
    share = .none
    lastFrame = nil
    onShareEnded?()
  }

  private func didDrawFirstFrame(_ size: MirrorGeometry.Size) {
    let target: AppShareMirrorView.ShareTarget
    switch share {
    case .starting(let t): target = t == "window" ? .window : .screen
    case .sharingWindow: target = .window
    default: target = .screen
    }
    lastFrame = (frameId, size, target)
    frameId += 1
    onFirstFrame?(lastFrame!.id, size, target)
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
    Task { try? await transport?.send(kind: .viewport, payload: payload) }
  }

  /// A touch aimed at the Mac, already mapped back through zoom and pan.
  func sendInput(_ payload: Data?) {
    guard case .connected = connection else { return }
    Task { try? await transport?.send(kind: .input, payload: payload) }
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
