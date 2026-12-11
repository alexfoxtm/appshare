import Foundation

/// Wire kinds the module speaks (from `StreamMessage.Kind` on the host).
/// The module invents no second wire protocol: every outbound message uses
/// one of these kinds, with the host's own field names.
enum MirrorWireKind: Int {
  case parameterSets = 0 // in: HEVC parameter sets
  case frame = 1 // in: one HEVC access unit, length-prefixed NALs (hvcC style)
  case windowList = 2 // in: windows, the offer, lock state
  case selectSource = 6 // out: what to stream
  case input = 8 // out: pointer, scroll, text or key aimed at the stream
  case viewport = 9 // out: the pane size and wanted rate — §6 rules it
  case cursorShape = 14 // in: the Mac's current cursor image
  case windowCommand = 15 // never sent by this contract
  case hostSettings = 16 // in: settings state
  case changeSettings = 17 // out: one control's fields plus a token
  case macInfo = 18 // in: who this Mac is, signed
  case pairResult = 20 // in: the answer to the pairing code
  case pairingWanted = 21 // out: "show your pairing code"
  case goodbye = 22 // in: why the host is closing this session
  case hello = 23 // out, first: who this device is
  case macPointer = 26 // in: where the Mac's pointer is
  case nextDisplay = 47 // out: move the Desktop to the next display
  case keyframeRequest = 44 // out: this picture was interrupted, send a keyframe
  case windowPicker = 202 // out: ask for / choose from the window list
  case viewerModeRequest = 216 // out: `{ generation, mode: "mirror", display, control }`
}

/// What the module takes from a kind 2 `WindowList`: the mirror grant's
/// displays and display, the window picker, the windows, `locked` and
/// `offConsole`. Decoded by the transport and handed over whole.
struct MirrorWindowList: Decodable {
  // Kept open: later rounds map the host's exact JSON. Unknown fields are
  // ignored so a newer host never breaks an older module.
  var displays: [MirrorDisplay]?
  var display: String?

  struct MirrorDisplay: Decodable {
    var id: String?
    var name: String?
  }
}

/// A kind 9 `Viewport` as this module sends it (§6). `scale`,
/// `fitSharedWindow` and `virtualDesktopCustom` are left out of the JSON:
/// nothing in this contract resizes a Mac window. The pane goes out when it
/// changes size, when the wanted frame rate changes, and when the local
/// pointer flag changes — never from `fit`, `setZoom`, `zoomBy`, a pinch or
/// a pan, and never a kind 15 alongside it.
struct MirrorViewportMessage: Encodable {
  var width: Double
  var height: Double
  var localCursor: Bool?
  var fps: Int?

  enum CodingKeys: String, CodingKey {
    case width, height, localCursor, fps
  }
}

/// Composes the kind 9 the module sends. Nil while the pane has no size.
func mirrorViewportMessage(
  pane: MirrorGeometry.Size, localCursor: Bool, fps: Int
) -> MirrorViewportMessage? {
  guard pane.width.isFinite, pane.height.isFinite, pane.width > 0, pane.height > 0 else {
    return nil
  }
  return MirrorViewportMessage(
    width: min(max(pane.width, 1), 16384),
    height: min(max(pane.height, 1), 16384),
    localCursor: localCursor,
    fps: min(max(fps, 24), 120)
  )
}

/// A touch aimed at the Mac, encoded as the host's `InputEvent` (kind 8).
/// Positions and deltas are fractions of the streamed frame (0…1), so the
/// host maps them onto the source wherever the Mac window sits (`Input.swift`).
/// The JSON matches the host decoder exactly: `{"pointer":{"_0":action,…}}`
/// and `{"scroll":{"x":…,"y":…,"dx":…,"dy":…}}`. A tap is leftDown + leftUp;
/// a hold sends nothing new — the down stays held. A later round binds the
/// offer-driven cases (text, key, gestures); pointer and scroll are fixed.
enum MirrorInput: Encodable {
  case pointer(action: String, x: Double, y: Double)
  case scroll(x: Double, y: Double, dx: Double, dy: Double)

  private enum CaseKey: String, CodingKey {
    case pointer, scroll
  }

  private enum PointerKey: String, CodingKey {
    case action = "_0"
    case x, y
  }

  private enum ScrollKey: String, CodingKey {
    case x, y, dx, dy
  }

  func encode(to encoder: Encoder) throws {
    var outer = encoder.container(keyedBy: CaseKey.self)
    switch self {
    case let .pointer(action, x, y):
      var inner = outer.nestedContainer(keyedBy: PointerKey.self, forKey: .pointer)
      try inner.encode(action, forKey: .action)
      try inner.encode(x, forKey: .x)
      try inner.encode(y, forKey: .y)
    case let .scroll(x, y, dx, dy):
      var inner = outer.nestedContainer(keyedBy: ScrollKey.self, forKey: .scroll)
      try inner.encode(x, forKey: .x)
      try inner.encode(y, forKey: .y)
      try inner.encode(dx, forKey: .dx)
      try inner.encode(dy, forKey: .dy)
    }
  }

  func payload() -> Data? {
    try? JSONEncoder().encode(self)
  }
}

/// The transport seam: TLS to the Mac's pinned key, hello first (kind 23),
/// then kinds 2, 16 and 18 in. Later rounds put the socket here; the module
/// only speaks in `MirrorWireKind` and never in a second protocol.
///
/// The session relies on three things:
/// - `open` returns or throws in bounded time.
/// - An `open` that throws leaves no connection active.
/// - `close` is safe to call when nothing is open, and twice in a row.
protocol MirrorTransport: AnyObject {
  /// Open the session to the Mac. The transport sends kind 23 first.
  func open(macId: String) async throws
  func close() async
  /// One JSON message out. Kind 15 is refused: it never leaves this module.
  func send(kind: MirrorWireKind, payload: Data?) async throws
  /// Set by the module. Called on the main queue.
  var onMessage: ((MirrorWireKind, Data) -> Void)? { get set }
  var onClose: ((MirrorGoodbye) -> Void)? { get set }
}

struct MirrorGoodbye {
  /// The host's own line for the person, shown as written.
  var message: String?
  /// Whether the module may reconnect by itself (sleep, restart, a route
  /// change) or the close is final until the caller connects again.
  var mayReconnect: Bool
}

/// The HEVC decoder seam. The native HEVC decoder is not in this repo: the
/// view draws through this protocol, and a stub reports no picture until a
/// decoder lands. `requestKeyframe` sends kind 44, at most once a second per
/// interruption, when the picture was interrupted.
protocol MirrorFrameDecoder: AnyObject {
  /// The latest decoded picture's stream size in pixels. Nil: draw nothing.
  var pictureSize: MirrorGeometry.Size? { get }
  /// Feed one kind 0/1 payload. True when a frame came out of it.
  func decode(_ data: Data, kind: MirrorWireKind) -> Bool
  /// A later frame of the same share changed size. Not readiness: the view
  /// applies §5.5 to its current zoom and pan.
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)? { get set }
  func requestKeyframe() async
  var onFirstFrame: ((MirrorGeometry.Size) -> Void)? { get set }
}

/// Round 1 stand-in: no decoder, no picture, no drawing. `getViewport()`
/// reports the empty viewport and commands resolve against it, so the zoom
/// model is testable end to end before the decoder lands.
final class UnavailableFrameDecoder: MirrorFrameDecoder {
  var pictureSize: MirrorGeometry.Size? { nil }
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)? {
    get { nil } set {}
  }
  var onFirstFrame: ((MirrorGeometry.Size) -> Void)? {
    get { nil } set {}
  }
  private var lastKeyframeRequest = Date.distantPast
  var keyframeRequests = 0

  func decode(_ data: Data, kind: MirrorWireKind) -> Bool { false }

  func requestKeyframe() async {
    // At most one kind 44 a second per interruption (§7.1).
    guard Date().timeIntervalSince(lastKeyframeRequest) >= 1 else { return }
    lastKeyframeRequest = Date()
    keyframeRequests += 1
  }
}
