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
  case ping = 10 // out: link probe; Mirror only
  case pong = 11 // in: the host's echo of one ping payload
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
  /// Out: one exact Space or workspace gesture, the Mac's `TrackpadGesture`.
  case trackpadGesture = 28
  case audio = 43
  case microphone = 48
  /// In: whether the cursor shape that follows is a standard macOS one.
  case cursorKind = 50
  case scopedAudio = 204
  case mirrorAudio = 223
  /// In: why a shared window's picture waits, or that it is back.
  case sharedWindowWait = 226
  case nextDisplay = 47 // out: move the Desktop to the next display
  case keyframeRequest = 44 // out: this picture was interrupted, send a keyframe
  case windowPicker = 202 // out: ask for / choose from the window list
  case windowArtwork = 215 // in: one app icon for a published window choice
  case scopedFieldFocus = 207 // in: a field hint scoped to the interactive display
  case viewerModeRequest = 216 // out: a display request or a Mac-approved window request
  case terminalSession = 210 // in/out: the Mac Terminal attachment's frames
  case fileTransfer = 209 // in/out: explicit file transfer; upload frames on a files link
  /// In: the Mac's text focus, `TextInputFocus` JSON, on the ordinary Mirror link only.
  case textInputFocus = 225
}

/// One kind 14 cursor: the Mac's current pointer image and where its tip is.
/// The body is the host's `CursorShapeBlob`: hotspot x, hotspot y, width and
/// height as big-endian Float32 in Mac points, then the cursor's PNG. Kind 50,
/// sent just before it, says whether it is one of macOS's standard cursors.
/// Decoding is pure and bounded here; the session turns the PNG into an image.
struct MirrorCursorShape: Equatable {
  static let headerBytes = 16
  /// A cursor PNG is a few KB (the 2x representation). The transport caps the
  /// message already; this keeps a hostile body from holding the whole cap.
  static let maxPNGBytes = 1 << 20
  /// No real cursor is anywhere near this; it only rejects nonsense.
  static let maxSide = 1024.0
  static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

  let hotspot: MirrorGeometry.Point
  let size: MirrorGeometry.Size
  let png: Data

  static func decode(_ data: Data) -> MirrorCursorShape? {
    guard data.count > headerBytes, data.count - headerBytes <= maxPNGBytes else { return nil }
    let bytes = [UInt8](data)
    func float(_ index: Int) -> Double {
      let offset = index * 4
      let bits = bytes[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
      return Double(Float(bitPattern: bits))
    }
    let hotspot = MirrorGeometry.Point(x: float(0), y: float(1))
    let size = MirrorGeometry.Size(width: float(2), height: float(3))
    guard size.width.isFinite, size.height.isFinite,
      size.width > 0, size.height > 0,
      size.width <= maxSide, size.height <= maxSide,
      hotspot.x.isFinite, hotspot.y.isFinite,
      hotspot.x >= 0, hotspot.y >= 0,
      hotspot.x <= size.width, hotspot.y <= size.height
    else { return nil }
    let png = data.dropFirst(headerBytes)
    guard png.starts(with: pngSignature) else { return nil }
    return MirrorCursorShape(hotspot: hotspot, size: size, png: Data(png))
  }
}

/// Kind 50: whether the kind 14 that follows is a standard macOS cursor or an
/// app's own. Its field is optional; an absent or malformed flag is unknown,
/// and a Mac from before it is taken as standard.
struct MirrorCursorKind: Decodable, Equatable {
  var standard: Bool?
}

/// Kind 226 `SharedWindowWait`: why a shared window's picture waits,
/// or that it is back. The host encodes a nil reason as `{}`. An unknown
/// reason or a malformed body is no message at all, so the last word stands
/// instead of being read as "back".
struct MirrorSharedWindowWait: Decodable, Equatable {
  enum Reason: String, Decodable, Equatable {
    case minimized
    case otherSpace
    case appHidden
  }

  let reason: Reason?
}

/// Ordinary screen catalogs tolerate new keys. The negotiated window
/// extension carries only the approved picture and its exact identity.
struct MirrorWindowList: Decodable {
  struct Window: Decodable, Equatable {
    var id: UInt32
    var title: String
    var appName: String
    var bundleID: String
    var width: Int
    var height: Int
  }

  /// The host always sends these two (`WindowList`, Switcher.swift). They are
  /// required here so `{}` is a withdrawal, never a legacy offer.
  var macName: String
  var windows: [Window]
  var viewerModes: MirrorViewerModeState?
  /// The Mac shows a placeholder, not its windows; no share can start.
  var locked: Bool?
  /// With `locked`: another user's session owns the Mac's console.
  var offConsole: Bool?
  /// The host chose the one window. A list with this and no viewer modes is
  /// not a legacy host: kind 6 needs the recipient's current grant.
  var scopedWindow: Bool?
  struct Audio: Decodable {
    enum State: String, Decodable { case off, pending, on, denied, unavailable }
    let version: Int
    let scope: String
    let sound: State
    let mic: State
    let soundRequest: String?
    let micRequest: String?
    /// Why an off microphone is not plain off: another device took it.
    let micNotice: String?
  }
  let mirrorAudio: Audio?
  let scopedAudio: String?
  let scopedMic: String?
  let microphone: Int?
  let isPreOfferWaitingList: Bool
  let isEmptyModeOffer: Bool
  // The Desktop, not a window and not the idle placeholder: the control
  // consent path is a whole-display path only.
  let isDesktopActive: Bool

  let launchID: String?

  /// The Mac's CFBundleShortVersionString, as its window list advertises it.
  /// Nil from a host without a bundle, so absence is never a version.
  let hostVersion: String?

  /// The ordinary picker's installed-app section, read only while it names the
  /// installed catalog. It stays apart from the exact window choices and is
  /// never a grant: an absent, foreign or malformed section is simply nil, and
  /// a list without it still decodes.
  let installedApps: MirrorInstalledCatalog?

  private enum ModeKeys: CodingKey { case active, mirror, singleWindow }
  private struct Field: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  private enum CodingKeys: String, CodingKey {
    case mirrorAudio, scopedAudio, scopedMic, microphone
    case macName, windows, viewerModes, locked, offConsole, scopedWindow, active, launchID, hostVersion
    case windowPicker
    case protocolVersion = "protocol"
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    macName = try fields.decode(String.self, forKey: .macName)
    windows = try fields.decode([Window].self, forKey: .windows)
    viewerModes = try fields.decodeIfPresent(MirrorViewerModeState.self, forKey: .viewerModes)
    locked = try fields.decodeIfPresent(Bool.self, forKey: .locked)
    offConsole = try fields.decodeIfPresent(Bool.self, forKey: .offConsole)
    scopedWindow = try fields.decodeIfPresent(Bool.self, forKey: .scopedWindow)
    mirrorAudio = try? fields.decode(Audio.self, forKey: .mirrorAudio)
    scopedAudio = try? fields.decode(String.self, forKey: .scopedAudio)
    scopedMic = try? fields.decode(String.self, forKey: .scopedMic)
    microphone = try? fields.decode(Int.self, forKey: .microphone)
    isDesktopActive =
      (try? fields.decode([String: [String: String]].self, forKey: .active)) == ["desktop": [:]]
    // Read once for every catalog: present must be a string (explicit null is
    // malformed), absent is simply unknown.
    if fields.contains(.hostVersion) {
      hostVersion = try fields.decode(String.self, forKey: .hostVersion)
    } else {
      hostVersion = nil
    }

    // The ordinary picker's installed section rides beside the exact window
    // choices. Only the installed catalog is kept; a malformed one is dropped
    // with the list still decoding, and a bad row was already dropped inside.
    let picker: MirrorInstalledCatalog? = try? fields.decodeIfPresent(
      MirrorInstalledCatalog.self, forKey: .windowPicker)
    installedApps = picker?.catalog == "installed" ? picker : nil

    // Before Hello the host omits viewerModes and encodes StreamSource.none.
    // Explicit nulls and a missing or malformed source are not that catalog.
    let idleCatalog = scopedWindow == true && windows.isEmpty
      && (!fields.contains(.locked) || locked == false)
      && (!fields.contains(.offConsole) || offConsole == false)
      && (try? fields.decode([String: [String: String]].self, forKey: .active)) == ["none": [:]]
    if let modes = viewerModes,
      try fields.nestedContainer(keyedBy: ModeKeys.self, forKey: .viewerModes).contains(.singleWindow)
    {
      if fields.contains(.launchID) { launchID = try fields.decode(String.self, forKey: .launchID) }
      else { launchID = nil }
      guard let single = modes.singleWindow, scopedWindow == true,
        !fields.contains(.locked) || locked == false, !fields.contains(.offConsole) || offConsole == false,
        !fields.contains(.protocolVersion) || (try? fields.decode(Int.self, forKey: .protocolVersion)) == 1,
        launchID.map(MirrorMirrorGrant.isNonzeroUUID) ?? true,
        try Self.validSingleWindow(single, modes: modes, windows: windows, idle: idleCatalog, decoder: decoder)
      else {
        throw DecodingError.dataCorruptedError(forKey: .viewerModes, in: fields,
          debugDescription: "Invalid single-window catalog")
      }
    } else {
      launchID = nil
    }
    isPreOfferWaitingList = idleCatalog && !fields.contains(.viewerModes)
    // Optional decoding alone conflates absent grants with explicit nulls.
    if idleCatalog, let viewerModes, viewerModes.offered.isEmpty,
      MirrorMirrorGrant.isLowercaseUUID(viewerModes.generation),
      let keys = try? fields.nestedContainer(keyedBy: ModeKeys.self, forKey: .viewerModes)
    {
      isEmptyModeOffer = !keys.contains(.active) && !keys.contains(.mirror)
    } else {
      isEmptyModeOffer = false
    }
  }

  // This extension is a closed, picture-only envelope. Checking the actual keys
  // also rejects explicit nulls and permissions outside the decoded subset.
  private static func validSingleWindow(
    _ single: MirrorViewerModeState.SingleWindow, modes: MirrorViewerModeState,
    windows: [Window], idle: Bool, decoder: Decoder
  ) throws -> Bool {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    let catalog = try decoder.container(keyedBy: Field.self)
    let state = try fields.nestedContainer(keyedBy: Field.self, forKey: .viewerModes)
    let modesContainer = try fields.nestedContainer(keyedBy: ModeKeys.self, forKey: .viewerModes)
    let body = try modesContainer.nestedContainer(keyedBy: Field.self, forKey: .singleWindow)
    let bodyKeys = Set(body.allKeys.map(\.stringValue))
    var modeKeys: Set<String> = ["generation", "offered", "singleWindow"]
    if single.phase == .granted { modeKeys.insert("active") }
    if single.version == 2, single.phase == .pending, single.choices?.isEmpty == true,
      modes.offered == ["windows"], modes.deniedPermission == "screenRecording"
    { modeKeys.insert("note") }
    guard Set(catalog.allKeys.map(\.stringValue)).isSubset(of: [
      "macName", "protocol", "hostVersion", "launchID", "scopedWindow", "active", "windows",
      "viewerModes", "locked", "offConsole", "windowPicker"
    ]), Set(state.allKeys.map(\.stringValue)) == modeKeys,
      single.version == 1 || single.version == 2, MirrorMirrorGrant.isNonzeroUUID(modes.generation),
      modes.offered.contains("windows"), Set(modes.offered).count == modes.offered.count,
      modes.offered.allSatisfy({ $0 == "windows" || $0 == "mirror" })
    else { return false }

    if single.phase == .offered { return idle && bodyKeys == ["version", "phase"] }
    guard let request = single.request, MirrorMirrorGrant.isNonzeroUUID(request),
      request != modes.generation else { return false }
    if single.phase == .pending {
      // v2 may add only the frozen choices; R never moves and the pending
      // generation may rotate when the choices are published.
      let base: Set<String> = ["version", "phase", "request"]
      guard idle, bodyKeys == base || (single.version == 2 && bodyKeys == base.union(["choices"]))
      else { return false }
      if bodyKeys.contains("choices") {
        guard single.version == 2, let choices = single.choices, choices.count <= 64,
          choices.allSatisfy({ MirrorMirrorGrant.isNonzeroUUID($0.id) }),
          Set(choices.map(\.id)).count == choices.count,
          choices.allSatisfy({ $0.id != request && $0.id != modes.generation }),
          choices.allSatisfy({ (1...128).contains($0.app.utf8.count) }),
          choices.allSatisfy({ $0.title.utf8.count <= 256 })
        else { return false }
      }
      return true
    }

    let base: Set<String> = ["version", "phase", "request", "windowId", "pictureScope"]
    guard bodyKeys == base || (single.version == 2 && bodyKeys == base.union(["control"])),
      modes.active == "windows", let id = single.windowId, id > 0,
      let scope = single.pictureScope, MirrorMirrorGrant.isNonzeroUUID(scope),
      scope != request, scope != modes.generation, windows.count == 1,
      windows[0].id == id, windows[0].width > 0, windows[0].height > 0,
      try fields.decode([String: [String: UInt32]].self, forKey: .active) == ["window": ["_0": id]]
    else { return false }
    if single.version == 1 {
      guard single.control == nil, single.choices == nil else { return false }
    } else {
      // A grant carries no choices, and control is either a true grant or absent.
      guard single.choices == nil else { return false }
      if bodyKeys.contains("control") { guard single.control == true else { return false } }
    }
    var rows = try fields.nestedUnkeyedContainer(forKey: .windows)
    let row = try rows.nestedContainer(keyedBy: Field.self)
    return Set(row.allKeys.map(\.stringValue)) == ["id", "title", "appName", "bundleID", "width", "height"]
  }
}

/// The host's `ViewerModeState`: one offer generation, the modes it offers,
/// which one is active, and the Mirror grant while Mirror is active.
struct MirrorViewerModeState: Decodable, Equatable {
  var generation: String
  var offered: [String]
  var active: String?
  var note: String?
  var deniedPermission: String? {
    switch note {
    case "permission:screenRecording": return "screenRecording"
    case "permission:accessibility": return "accessibility"
    default: return nil
    }
  }
  /// The Mac's own words for the person, when it has any. A permission token
  /// is not words (Sources already names it) and a blank note says nothing.
  var spokenNote: String? {
    guard let note else { return nil }
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("permission:") else { return nil }
    return note
  }
  var mirror: MirrorMirrorGrant?
  var singleWindow: SingleWindow?
  /// Presence-only marker for a sibling Terminal approval. The Mirror
  /// control path is one feature: a catalog carrying this is mixed and is
  /// refused whole rather than read for its Mirror half.
  var terminalConsent: PresentMarker?

  struct PresentMarker: Decodable, Equatable {
    init(from decoder: Decoder) throws {}
  }

  struct SingleWindow: Decodable, Equatable {
    enum Phase: String, Decodable { case offered, pending, granted }

    /// One exact sharable window in a v2 pending offer. The Mac names it by
    /// an opaque fresh UUID; paths, process ids and window numbers never
    /// travel. `title` may be empty, in which case the surface shows `app`.
    struct Choice: Decodable, Equatable {
      let id: String
      let app: String
      let title: String

      private struct Field: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
      }

      init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        guard Set(fields.allKeys.map(\.stringValue)) == ["id", "app", "title"] else {
          throw DecodingError.dataCorruptedError(
            forKey: Field(stringValue: "id"), in: fields,
            debugDescription: "Invalid window choice")
        }
        id = try fields.decode(String.self, forKey: Field(stringValue: "id"))
        app = try fields.decode(String.self, forKey: Field(stringValue: "app"))
        title = try fields.decode(String.self, forKey: Field(stringValue: "title"))
      }
    }

    let version: Int
    let phase: Phase
    let request: String?
    let windowId: UInt32?
    let pictureScope: String?
    /// v2 granted only: the Mac also grants scoped input for this picture.
    /// Omitted when input is unavailable; false is never valid.
    let control: Bool?
    /// v2 pending only: the exact windows offered for this request. Absent
    /// means loading; an empty array means no available window.
    let choices: [Choice]?
  }

  /// True while this list offers Mirror.
  var offersMirror: Bool { offered.contains("mirror") }
}

/// The host's `ViewerMirrorState`: the Mirror display offer and this
/// connection's capture and input grants.
struct MirrorMirrorGrant: Decodable, Equatable {
  struct Display: Decodable, Equatable {
    var id: String
    var name: String
    var role: String?
  }

  var displays: [Display]
  var display: String
  var canControl: Bool
  /// The live input grant. View-only shares and older hosts omit it.
  var controlScope: String?
  var inputPaused: Bool?
  /// The capture's identity, stable across offer and input changes.
  var pictureScope: String?
  var automaticControl: Bool?
  var fieldTap: Int?
  var onlyDisplay: Bool?
  /// Mac 331: the approval state for input on this display. Absent from an
  /// older Mac, which therefore never offers control.
  var controlConsent: MirrorControlConsent?
  /// Why this viewer has no control offer: "taken", "stopped" or a newer
  /// Mac's code. Never an offer.
  var controlHold: String?
  /// The Mac's Spaces offer for the shown display. A malformed offer is no
  /// offer (never a failed list): the phone then shows no desktop row.
  var spaces: MirrorSpacesOffer?

  private struct Field: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    func key(_ name: String) -> Field { Field(stringValue: name) }
    displays = try fields.decode([Display].self, forKey: key("displays"))
    display = try fields.decode(String.self, forKey: key("display"))
    canControl = try fields.decode(Bool.self, forKey: key("canControl"))
    controlScope = try fields.decodeIfPresent(String.self, forKey: key("controlScope"))
    inputPaused = try fields.decodeIfPresent(Bool.self, forKey: key("inputPaused"))
    pictureScope = try fields.decodeIfPresent(String.self, forKey: key("pictureScope"))
    automaticControl = try fields.decodeIfPresent(Bool.self, forKey: key("automaticControl"))
    fieldTap = try fields.decodeIfPresent(Int.self, forKey: key("fieldTap"))
    onlyDisplay = try fields.decodeIfPresent(Bool.self, forKey: key("onlyDisplay"))
    controlConsent = try fields.decodeIfPresent(MirrorControlConsent.self, forKey: key("controlConsent"))
    controlHold = try fields.decodeIfPresent(String.self, forKey: key("controlHold"))
    // The Mac's Spaces are a bonus on this grant: a bad one is dropped here,
    // never turned into a closed link.
    spaces = (try? fields.decodeIfPresent(MirrorSpacesOffer.self, forKey: key("spaces"))) ?? nil
  }

  static let maxDisplays = 32
  static let virtualDisplayID = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"
  static let zeroUUID = "00000000-0000-0000-0000-000000000000"

  /// Lowercase 8-4-4-4-12 UUID, 36 ASCII bytes: the host's
  /// `ScopedField.validToken`, which `WindowPickerMessage.isLowercaseUUID` follows.
  static func isLowercaseUUID(_ token: String) -> Bool {
    guard token.count == 36, token == token.lowercased(),
      let parsed = UUID(uuidString: token)
    else { return false }
    return parsed.uuidString.lowercased() == token
  }

  static func isNonzeroUUID(_ id: String) -> Bool {
    isLowercaseUUID(id) && id != zeroUUID
  }

  /// The host's own validity rule (`ViewerMirrorState.valid`): a bounded,
  /// unique display list that contains the selected display, and scopes
  /// that are what they claim. A grant that fails it grants nothing. The
  /// host also checks `workspaces`, which this subtree does not decode
  /// (review L3): a drift risk only, since the host never emits an invalid one.
  var valid: Bool {
    let ids = displays.map(\.id)
    return ids.count <= Self.maxDisplays
      && Set(ids).count == ids.count
      && ids.contains(display)
      && ids.allSatisfy(Self.isNonzeroUUID)
      // The input scope is a fresh nonzero identity, never the display it
      // types into and never the picture it rides on.
      && (controlScope.map {
        canControl && Self.isNonzeroUUID($0) && $0 != display
      } ?? true)
      && (pictureScope.map {
        Self.isNonzeroUUID($0) && $0 != controlScope && !ids.contains($0)
      } ?? true)
      && (controlConsent?.agrees(controlScope: controlScope, pictureScope: pictureScope) ?? true)
  }
}

/// Both choices must be known. Zero means Auto independently for each one.
struct MirrorStreamPreferences: Equatable {
  let maxFrameRate: Int
  let maxStreamLongEdge: Int

  init?(maxFrameRate: Int?, maxStreamLongEdge: Int?) {
    guard let maxFrameRate, [0, 30, 60, 120].contains(maxFrameRate),
      let maxStreamLongEdge, [0, 1280, 1920, 2560, 3840].contains(maxStreamLongEdge)
    else { return nil }
    self.maxFrameRate = maxFrameRate
    self.maxStreamLongEdge = maxStreamLongEdge
  }

  init?(selection: [String: Any]) {
    func number(_ key: String) -> Int? {
      guard let value = selection[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID()
      else { return nil }
      return value as? Int
    }
    self.init(maxFrameRate: number("maxFrameRate"), maxStreamLongEdge: number("maxStreamLongEdge"))
  }

  func fps(on display: Int) -> Int {
    let ceiling = min(120, max(24, display > 0 ? display : 60))
    return maxFrameRate == 0 ? ceiling : min(ceiling, maxFrameRate)
  }

  var autoFPS: Bool? { maxFrameRate == 0 ? true : nil }
  var longEdge: Int? { maxStreamLongEdge == 0 ? nil : maxStreamLongEdge }
}

/// Kind 216 `ViewerModeRequest` as the host parses it (`ViewerModeRequest.parse`):
/// a lowercase UUID generation and only the fields for the requested mode.
struct MirrorViewerModeRequest: Encodable, Equatable {
  var generation: String
  var mode: String
  var display: String?
  var control: Bool?
  var singleWindow: Int?
  /// Mac 331: present only on one deliberate control ask, always `1`. An
  /// older parser ignores it and stays view-only because `control` is false.
  var mirrorControlConsent: Int?
  var fps: Int?
  var maxStreamLongEdge: Int?
  var autoFPS: Bool?
  var w: Int?
  var h: Int?
}

/// Composes the kind 216 a screen share sends, or nil when this list does not
/// let it: no Mirror offer, a malformed generation, a display the offer does
/// not list, or Control when the grant cannot give it. `displayId` nil means
/// the display the Mac already shows.
func mirrorViewerModeRequest(
  windowList: MirrorWindowList, displayId: String?, control: Bool?
) -> MirrorViewerModeRequest? {
  guard let modes = windowList.viewerModes, modes.offersMirror,
    MirrorMirrorGrant.isLowercaseUUID(modes.generation)
  else { return nil }
  guard let mirror = modes.mirror else {
    // A mode switch before any Mirror grant: no display to name, and the
    // host cannot give Control without one. An explicit view-only is kept;
    // nil alone lets the host's automatic Control decide
    // (`HostViewerModeSession.begin`).
    guard displayId == nil, control != true else { return nil }
    return MirrorViewerModeRequest(
      generation: modes.generation, mode: "mirror", control: control)
  }
  guard mirror.valid else { return nil }
  let display = displayId ?? mirror.display
  guard mirror.displays.contains(where: { $0.id == display }) else { return nil }
  // One rule with what `getSources` publishes: Control needs the grant
  // and unpaused input.
  if control == true, !mirror.canControl || mirror.inputPaused == true { return nil }
  return MirrorViewerModeRequest(
    generation: modes.generation, mode: "mirror", display: display, control: control)
}

/// What one kind 2 lets this connection do, by a single rule for what
/// `getSources` publishes and what `shareScreen`/`stopSharing` send.
struct MirrorEligibility: Equatable {
  enum Share: Equatable {
    case none
    /// A genuine legacy list: kind 6 carries the source.
    case legacyDesktop
    /// A viewer-mode list: kind 216 carries the request.
    case viewerMode
  }

  var share: Share = .none
  var displayId: String?
  var displays: [MirrorMirrorGrant.Display] = []
  var canControl = false
  var inputPaused = false
  var windowOffered = false
}

/// Classifies the host catalog. Mirror sessions admit only the viewer-mode
/// result. A locked or off-console Mac offers nothing, and a scoped list
/// without viewer modes cannot be treated as a legacy Desktop offer.
func mirrorEligibility(_ list: MirrorWindowList) -> MirrorEligibility {
  if list.locked == true || list.offConsole == true { return MirrorEligibility() }
  guard let modes = list.viewerModes else {
    guard list.scopedWindow != true else { return MirrorEligibility() }
    return MirrorEligibility(share: .legacyDesktop)
  }
  guard modes.offersMirror, MirrorMirrorGrant.isLowercaseUUID(modes.generation) else {
    return MirrorEligibility()
  }
  if let mirror = modes.mirror, !mirror.valid { return MirrorEligibility() }
  let mirror = modes.mirror
  return MirrorEligibility(
    share: .viewerMode,
    displayId: mirror?.display,
    displays: mirror?.displays ?? [],
    canControl: mirror?.canControl == true && mirror?.inputPaused != true,
    inputPaused: mirror?.inputPaused == true,
    windowOffered: modes.offered.contains("windows"))
}

/// The host's `StreamSource` (kind 6), in the JSON Swift's Codable gives it:
/// `{"desktop":{}}`, `{"window":{"_0":id}}` or `{"none":{}}`.
enum MirrorStreamSource: Equatable {
  case none
  case desktop
  case window(UInt32)

  func payload() -> Data? {
    let body: [String: Any]
    switch self {
    case .none: body = ["none": [String: Any]()]
    case .desktop: body = ["desktop": [String: Any]()]
    case let .window(id): body = ["window": ["_0": Int(id)]]
    }
    return try? JSONSerialization.data(withJSONObject: body)
  }
}

/// A kind 9 `Viewport` as this module sends it (§6). `scale`,
/// `fitSharedWindow` and `virtualDesktopCustom` are left out of the JSON:
/// nothing in this contract resizes a Mac window. The pane goes out when it
/// changes size, when a stream cap or the Auto signal changes, and when the
/// local pointer flag changes — never from `fit`, `setZoom`, `zoomBy`, a
/// pinch or a pan, and never a kind 15 alongside it.
struct MirrorViewportMessage: Encodable, Equatable {
  var width: Double
  var height: Double
  var localCursor: Bool?
  var fps: Int?
  var maxStreamLongEdge: Int?
  var autoFPS: Bool?
  var mirrorPictureScope: String?

  enum CodingKeys: String, CodingKey {
    case width, height, localCursor, fps, maxStreamLongEdge, autoFPS, mirrorPictureScope
  }
}

/// Pane geometry may outlive a connection. Stream choices cannot.
func mirrorViewportMessage(
  pane: MirrorGeometry.Size, localCursor: Bool, displayFPS: Int, preferences: MirrorStreamPreferences
) -> MirrorViewportMessage {
  MirrorViewportMessage(
    width: pane.width, height: pane.height, localCursor: localCursor,
    fps: preferences.fps(on: displayFPS), maxStreamLongEdge: preferences.longEdge,
    autoFPS: preferences.autoFPS)
}

/// The `w`/`h` one initial screen request carries: only "Match this device"
/// takes a size, the resting slot when JS laid one out and the live pane
/// otherwise. An unusable size composes nothing, so the Mac keeps its refusal.
func matchRequestWH(
  _ match: MirrorGeometry.Size?, pane: MirrorGeometry.Size?, for display: String?
) -> (w: Int, h: Int)? {
  guard display == MirrorMirrorGrant.virtualDisplayID else { return nil }
  guard let size = match ?? pane,
    size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0
  else { return nil }
  return (
    w: Int(min(max(size.width, 1), 16384).rounded()),
    h: Int(min(max(size.height, 1), 16384).rounded())
  )
}

/// Kind 202, the one choice message a v2 window request sends: the Mac's
/// pending request R and one opaque id from its frozen choices. No app name,
/// window number, path or wildcard ever travels.
struct MirrorWindowPickerChoice: Encodable, Equatable {
  var action = "choose"
  var offer: String
  var id: String
}

/// Kind 202 `open`: one installed row the Mac listed for this offer, named
/// only by its opaque id. Exactly the three string keys `action`, `offer` and
/// `id`; no bundle id, path, pid, window number or wildcard ever travels.
/// Both ids are canonical nonzero lowercase UUIDs and the row is never the
/// offer itself.
struct MirrorInstalledOpenRequest: Encodable, Equatable {
  var action = "open"
  var offer: String
  var id: String

  private init(offer: String, id: String) {
    self.offer = offer
    self.id = id
  }

  static func make(offer: String, id: String) -> MirrorInstalledOpenRequest? {
    guard MirrorMirrorGrant.isNonzeroUUID(offer), MirrorMirrorGrant.isNonzeroUUID(id),
      offer != id
    else { return nil }
    return MirrorInstalledOpenRequest(offer: offer, id: id)
  }
}

/// Kind 202, in: the installed-app catalog for this offer, the ordinary window
/// picker's catalog. It never joins the exact window choices, which stay
/// exactly `{id, app, title}`: a list without this section still decodes, and a
/// row here is never a window grant. Every row is an opaque per-offer id;
/// bundle ids, paths and pids are not read.
struct MirrorInstalledCatalog: Decodable, Equatable {
  /// The Mac's bounds (`WindowPickerState` and `WindowPickerIcon`).
  static let maxApps = 48 * 10
  static let maxApp = 128
  static let maxTitle = 256
  static let maxDetail = 32
  static let maxNote = 160
  static let maxIconEncoded = ((13 * 1024 + 2) / 3) * 4

  struct App: Decodable, Equatable {
    let id: String
    let app: String
    let title: String
    let kind: String?
    let detail: String?
    /// Base64 of one 56x56 PNG. A malformed or oversize icon is dropped, not
    /// the row.
    let iconPNG: String?

    private struct Field: CodingKey {
      let stringValue: String
      var intValue: Int? { nil }
      init(stringValue: String) { self.stringValue = stringValue }
      init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Field.self)
      func key(_ name: String) -> Field { Field(stringValue: name) }
      id = try fields.decode(String.self, forKey: key("id"))
      app = try fields.decode(String.self, forKey: key("app"))
      title = try fields.decode(String.self, forKey: key("title"))
      guard MirrorMirrorGrant.isNonzeroUUID(id), (1...MirrorInstalledCatalog.maxApp).contains(app.utf8.count),
        title.utf8.count <= MirrorInstalledCatalog.maxTitle
      else {
        throw DecodingError.dataCorruptedError(
          forKey: key("id"), in: fields, debugDescription: "Invalid installed app")
      }
      let rawKind = try fields.decodeIfPresent(String.self, forKey: key("kind"))
      kind = rawKind.flatMap { $0.utf8.count <= 16 ? $0 : nil }
      let rawDetail = try fields.decodeIfPresent(String.self, forKey: key("detail"))
      detail = rawDetail.flatMap { $0.utf8.count <= MirrorInstalledCatalog.maxDetail ? $0 : nil }
      let encoded = try? fields.decode(String.self, forKey: key("iconPNG"))
      iconPNG = encoded.flatMap { $0.utf8.count <= MirrorInstalledCatalog.maxIconEncoded ? $0 : nil }
    }
  }

  let catalog: String?
  let offer: String?
  let choices: [App]
  let note: String?

  private enum CodingKeys: String, CodingKey { case catalog, offer, choices, note }

  /// One bad row is dropped, not the whole section: this list is a convenience
  /// beside the exact window choices, never a grant.
  private struct Row: Decodable {
    let app: App?
    init(from decoder: Decoder) throws { app = try? App(from: decoder) }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    catalog = try fields.decodeIfPresent(String.self, forKey: .catalog)
    let rawOffer = try fields.decodeIfPresent(String.self, forKey: .offer)
    offer = rawOffer.flatMap { MirrorMirrorGrant.isNonzeroUUID($0) ? $0 : nil }
    note = (try fields.decodeIfPresent(String.self, forKey: .note))
      .map { String($0.prefix(Self.maxNote)) }
    let rows = (try? fields.decode([Row].self, forKey: .choices)) ?? []
    var seen: Set<String> = []
    choices = Array(
      rows.compactMap(\.app).filter { seen.insert($0.id).inserted }.prefix(Self.maxApps))
  }
}

/// Kind 202 `artwork`: the ask for the app icons of a published choices list
/// (exactly four string keys), or for one drawn row's window still (those
/// plus the choice, exactly five). At most 512 bytes. No reply, no error and
/// no end marker; an older Mac drops it and choose still works.
struct MirrorWindowArtworkRequest: Encodable, Equatable {
  var action = "artwork"
  var kind: String
  var offer: String
  var generation: String
  var choice: String?

  enum CodingKeys: String, CodingKey { case action, kind, offer, generation, choice }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(action, forKey: .action)
    try container.encode(kind, forKey: .kind)
    try container.encode(offer, forKey: .offer)
    try container.encode(generation, forKey: .generation)
    try container.encodeIfPresent(choice, forKey: .choice)
  }

  /// Composes one only from two canonical nonzero UUIDs that differ: the
  /// pending request and the generation of the list that carried choices.
  static func make(offer: String, generation: String) -> MirrorWindowArtworkRequest? {
    guard MirrorMirrorGrant.isNonzeroUUID(offer), MirrorMirrorGrant.isNonzeroUUID(generation),
      offer != generation
    else { return nil }
    return MirrorWindowArtworkRequest(kind: "icon", offer: offer, generation: generation, choice: nil)
  }

  /// Composes one still ask: the icon's two ids plus the drawn row's choice,
  /// all canonical nonzero UUIDs, the choice different from both. Anything
  /// else is dropped in silence, exactly like a bad icon ask.
  static func makeStill(offer: String, generation: String, choice: String)
    -> MirrorWindowArtworkRequest?
  {
    guard MirrorMirrorGrant.isNonzeroUUID(offer), MirrorMirrorGrant.isNonzeroUUID(generation),
      MirrorMirrorGrant.isNonzeroUUID(choice),
      offer != generation, choice != offer, choice != generation
    else { return nil }
    return MirrorWindowArtworkRequest(
      kind: "still", offer: offer, generation: generation, choice: choice)
  }
}

/// One picture crossing to JavaScript: the choice it belongs to and a bounded
/// data URI an Image can draw. A PNG is an icon, a JPEG a still; the magic
/// decides, so no new kind number travels. Never a file, and never logged.
struct MirrorWindowArtwork: Equatable {
  let offerId: String
  let choiceId: String
  let kind: String
  let uri: String
}

/// One kind 215 picture the phone kept: its choice, its kind and the exact
/// image bytes. At most one icon and one still per choice.
struct MirrorWindowArtworkImage: Equatable {
  let choiceId: String
  let kind: String
  let payloadBytes: Int
  let image: Data
}

/// The phone's side of window artwork on the exact-window link, kept pure so
/// the offline probe can prove every refusal and clear rule. One instance is
/// one live choices list: a new list clears it, and nothing here touches disk.
struct MirrorWindowArtworkStore {
  /// The transport refuses anything above this before allocating.
  static let maxPayload = 65_536
  static let maxImage = 16_384
  static let maxTotal = 262_144
  static let idBytes = 36
  static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
  static let jpegSignature = Data([0xFF, 0xD8, 0xFF])
  /// A still fits the thumbnail box the design captures: 208 by 132 at most.
  static let stillMaxWidth = 208
  static let stillMaxHeight = 132

  private(set) var offer: String?
  private(set) var generation: String?
  private(set) var choices: [String] = []
  /// (Kind, choice) pairs reserved or accepted: at most one icon and one
  /// still per choice, and a still never stands in for an icon.
  private(set) var received: Set<ReceivedArtwork> = []
  /// Payload bytes reserved or accepted, never above `maxTotal`.
  private(set) var totalBytes = 0
  /// Accepted pictures in arrival order, as the facade serves them.
  private(set) var accepted: [MirrorWindowArtwork] = []
  private var asked: (offer: String, generation: String)?
  /// Choice ids whose still was already asked under the live offer.
  private var askedStills: Set<String> = []

  struct ReceivedArtwork: Hashable {
    let kind: String
    let choiceId: String
  }

  /// Starts a list, or repeats it. True only for a new list, which resets the
  /// pictures; a repeat keeps them. A rotated generation may ask again.
  @discardableResult
  mutating func begin(offer: String, generation: String, choices: [String]) -> Bool {
    if self.offer == offer, self.choices == choices {
      self.generation = generation
      return false
    }
    reset()
    self.offer = offer
    self.generation = generation
    self.choices = choices
    return true
  }

  /// The one icon ask for this list, or nil when this generation was already asked.
  mutating func ask() -> MirrorWindowArtworkRequest? {
    guard let offer, let generation, !choices.isEmpty,
      asked?.offer != offer || asked?.generation != generation,
      let request = MirrorWindowArtworkRequest.make(offer: offer, generation: generation)
    else { return nil }
    asked = (offer, generation)
    return request
  }

  /// One drawn row's still ask, or nil when the row is unknown, already asked
  /// or the offer is not live. Repeats are ignored; a new list starts over.
  mutating func askStill(_ choiceId: String) -> MirrorWindowArtworkRequest? {
    guard let offer, let generation, choices.contains(choiceId),
      !askedStills.contains(choiceId),
      let request = MirrorWindowArtworkRequest.makeStill(
        offer: offer, generation: generation, choice: choiceId)
    else { return nil }
    askedStills.insert(choiceId)
    return request
  }

  /// Validates one kind 215 body and reserves its choice and bytes before the
  /// asynchronous decode; `release` gives both back when the image is bad.
  mutating func reserve(_ payload: Data) -> MirrorWindowArtworkImage? {
    guard payload.count >= Self.idBytes * 2 + Self.jpegSignature.count,
      payload.count <= Self.maxPayload, totalBytes + payload.count <= Self.maxTotal
    else { return nil }
    let bytes = [UInt8](payload)
    guard let offer = String(bytes: bytes[0..<Self.idBytes], encoding: .ascii),
      let choice = String(bytes: bytes[Self.idBytes..<Self.idBytes * 2], encoding: .ascii),
      MirrorMirrorGrant.isNonzeroUUID(offer), MirrorMirrorGrant.isNonzeroUUID(choice),
      offer == self.offer, choices.contains(choice)
    else { return nil }
    let image = payload.subdata(in: Self.idBytes * 2..<payload.count)
    guard image.count <= Self.maxImage else { return nil }
    let kind: String
    if image.starts(with: Self.pngSignature) {
      kind = "icon"
    } else if image.starts(with: Self.jpegSignature) {
      kind = "still"
    } else {
      return nil
    }
    let key = ReceivedArtwork(kind: kind, choiceId: choice)
    guard !received.contains(key) else { return nil }
    received.insert(key)
    totalBytes += payload.count
    return MirrorWindowArtworkImage(
      choiceId: choice, kind: kind, payloadBytes: payload.count, image: image)
  }

  /// Keeps a decoded picture under the reservation `reserve` made. Returns what
  /// to publish, or nil when the list moved and the picture is dropped.
  @discardableResult
  mutating func commit(_ image: MirrorWindowArtworkImage) -> MirrorWindowArtwork? {
    guard let offer,
      received.contains(ReceivedArtwork(kind: image.kind, choiceId: image.choiceId)),
      !accepted.contains(where: { $0.choiceId == image.choiceId && $0.kind == image.kind })
    else { return nil }
    let prefix = image.kind == "still" ? "data:image/jpeg;base64," : "data:image/png;base64,"
    let artwork = MirrorWindowArtwork(
      offerId: offer, choiceId: image.choiceId, kind: image.kind,
      uri: prefix + image.image.base64EncodedString())
    accepted.append(artwork)
    return artwork
  }

  /// A failed decode drops the picture; the choice and its bytes are free again.
  mutating func release(_ image: MirrorWindowArtworkImage) {
    guard received.remove(ReceivedArtwork(kind: image.kind, choiceId: image.choiceId)) != nil
    else { return }
    totalBytes -= image.payloadBytes
  }

  /// Gone on choose, close, lock, background, a new list or leaving.
  mutating func clear() { reset() }

  private mutating func reset() {
    offer = nil
    generation = nil
    choices = []
    received = []
    totalBytes = 0
    accepted = []
    asked = nil
    askedStills = []
  }
}

/// A touch, key or text aimed at the Mac, encoded as the host's `InputEvent`
/// (kind 8). Positions and deltas are fractions of the streamed frame (0…1),
/// so the host maps them onto the source wherever the Mac window sits
/// (`Input.swift`). Every event is stamped with the input scope the Mac
/// granted (`scopedWindowSwitch`); without one nothing is encoded. The JSON
/// matches the host decoder exactly: `{"pointer":{"_0":action,…}}`,
/// `{"scroll":{"x":…,"y":…,"dx":…,"dy":…}}`, `{"text":{"_0":"…"}}` and
/// `{"key":{"hidUsage":…,"down":…,"modifiers":…}}`.
enum MirrorInput: Encodable {
  case pointer(action: String, x: Double, y: Double)
  case scroll(x: Double, y: Double, dx: Double, dy: Double)
  case text(String)
  case key(hidUsage: UInt32, down: Bool, modifiers: UInt32)

  private enum CaseKey: String, CodingKey {
    case pointer, scroll, text, key
  }

  private enum PointerKey: String, CodingKey {
    case action = "_0"
    case x, y, fieldTap, fieldTapScope
  }

  private enum ScrollKey: String, CodingKey {
    case x, y, dx, dy
  }

  private enum TextKey: String, CodingKey {
    case value = "_0"
  }

  private enum KeyKey: String, CodingKey {
    case hidUsage, down, modifiers
  }

  func encode(to encoder: Encoder) throws {
    try encode(to: encoder, fieldTap: nil, scope: nil)
  }

  fileprivate func encode(to encoder: Encoder, fieldTap: String?, scope: String?) throws {
    var outer = encoder.container(keyedBy: CaseKey.self)
    switch self {
    case let .pointer(action, x, y):
      var inner = outer.nestedContainer(keyedBy: PointerKey.self, forKey: .pointer)
      try inner.encode(action, forKey: .action)
      try inner.encode(x, forKey: .x)
      try inner.encode(y, forKey: .y)
      if action == "leftUp", let fieldTap, let scope {
        try inner.encode(fieldTap, forKey: .fieldTap)
        try inner.encode(scope, forKey: .fieldTapScope)
      }
    case let .scroll(x, y, dx, dy):
      var inner = outer.nestedContainer(keyedBy: ScrollKey.self, forKey: .scroll)
      try inner.encode(x, forKey: .x)
      try inner.encode(y, forKey: .y)
      try inner.encode(dx, forKey: .dx)
      try inner.encode(dy, forKey: .dy)
    case let .text(text):
      var inner = outer.nestedContainer(keyedBy: TextKey.self, forKey: .text)
      try inner.encode(text, forKey: .value)
    case let .key(hidUsage, down, modifiers):
      var inner = outer.nestedContainer(keyedBy: KeyKey.self, forKey: .key)
      try inner.encode(hidUsage, forKey: .hidUsage)
      try inner.encode(down, forKey: .down)
      try inner.encode(modifiers, forKey: .modifiers)
    }
  }

  /// One scoped InputEvent. The stamp is the input scope C, never a picture,
  /// request or window grant; a missing or malformed scope encodes nothing.
  func payload(scopedWindowSwitch: String, fieldTap: String? = nil) -> Data? {
    guard isBounded, MirrorMirrorGrant.isNonzeroUUID(scopedWindowSwitch) else { return nil }
    return try? JSONEncoder().encode(
      ScopedInput(event: self, scopedWindowSwitch: scopedWindowSwitch, fieldTap: fieldTap))
  }

  /// Defense in depth behind the view: a coordinate is a frame fraction and
  /// every number is finite. Text stays one bounded commit.
  private var isBounded: Bool {
    switch self {
    case let .pointer(_, x, y):
      return x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y)
    case let .scroll(x, y, dx, dy):
      return x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y)
        && dx.isFinite && dy.isFinite
    case let .text(text):
      return text.utf8.count <= MirrorCommittedText.maxEventBytes
    case .key:
      return true
    }
  }
}

/// One committed string from the keyboard, cut into the events the Mac
/// accepts. A text event takes at most 8 KiB of UTF-8 and no C0/C1 control,
/// line separator or function-key private use (`ScopedFieldFocus.accepts`),
/// so printable text travels in bounded runs and newline, tab, backspace and
/// delete travel as HID taps in order, the way Android sends them. A run is
/// cut only between extended grapheme clusters: an emoji sequence, a flag or
/// a base with its combining marks never splits. Over the phone's own 64 KiB
/// event bound nothing is sent at all, rather than an unbounded burst.
enum MirrorCommittedText {
  /// The Mac's text bound (`ScopedFieldFocus.accepts(.text)`).
  static let maxTextBytes = 8 << 10
  /// The phone's per-event bound, also `MirrorInput`'s text bound.
  static let maxEventBytes = 64 << 10

  static func events(_ text: String) -> [MirrorInput] {
    guard !text.isEmpty, text.utf8.count <= maxEventBytes else { return [] }
    var events: [MirrorInput] = []
    var run = ""
    var runBytes = 0
    func flush() {
      guard !run.isEmpty else { return }
      events.append(.text(run))
      run = ""
      runBytes = 0
    }
    func tap(_ usage: UInt32) {
      flush()
      events.append(.key(hidUsage: usage, down: true, modifiers: 0))
      events.append(.key(hidUsage: usage, down: false, modifiers: 0))
    }
    for character in text {
      switch character {
      case "\n", "\r", "\r\n": tap(MirrorHID.returnKey)
      case "\t": tap(MirrorHID.tab)
      case "\u{8}": tap(MirrorHID.backspace)
      case "\u{7f}": tap(MirrorHID.forwardDelete)
      default:
        // One refused unit makes the Mac drop the whole event; drop just
        // that unit so the rest of the cluster and run still arrives.
        var kept = ""
        for scalar in character.unicodeScalars where !refused(scalar) {
          kept.unicodeScalars.append(scalar)
        }
        guard !kept.isEmpty else { continue }
        let bytes = kept.utf8.count
        if runBytes + bytes > maxTextBytes { flush() }
        // What is left of one cluster over the bound cannot travel as text.
        guard bytes <= maxTextBytes else { continue }
        run.append(contentsOf: kept)
        runBytes += bytes
      }
    }
    flush()
    return events
  }

  /// The Mac's text character rule: printable UTF-16 units only.
  private static func refused(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value < 0x20 || (0x7f...0x9f).contains(scalar.value)
      || scalar.value == 0x2028 || scalar.value == 0x2029
      || (0xf700...0xf8ff).contains(scalar.value)
  }
}

private struct ScopedInput: Encodable {
  let event: MirrorInput
  let scopedWindowSwitch: String
  let fieldTap: String?

  private enum CodingKeys: String, CodingKey { case scopedWindowSwitch }

  func encode(to encoder: Encoder) throws {
    try event.encode(to: encoder, fieldTap: fieldTap, scope: scopedWindowSwitch)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(scopedWindowSwitch, forKey: .scopedWindowSwitch)
  }
}

/// Read by the adapter from the wire header of this link.
struct MirrorInbound {
  let owner: Int
  let kind: MirrorWireKind
  let payload: Data
  let isKeyframe: Bool

  init(owner: Int, kind: MirrorWireKind, payload: Data, isKeyframe: Bool = false) {
    self.owner = owner
    self.kind = kind
    self.payload = payload
    self.isKeyframe = isKeyframe
  }
}

/// One immutable connection handle. Closing it only revokes this socket.
/// Recheck authorization at write admission, after any adapter-side wait
/// and immediately before committing a packet. Call once per packet.
/// A closed link rejects writes and close is idempotent.
typealias MirrorWriteCommit = @MainActor (_ write: () -> Void) -> Bool

@MainActor
protocol MirrorLink: AnyObject {
  func send(
    kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit
  ) async throws
  /// Revoke this link and cancel its queued writes before returning within
  /// the adapter's bounded close deadline. Safe to call more than once.
  func close() async
}

extension MirrorLink {
  func send(
    kind: MirrorWireKind, payload: Data?, authorize: @escaping @MainActor () -> Bool
  ) async throws {
    try await send(kind: kind, payload: payload, commit: { write in
      guard authorize() else { return false }
      write()
      return true
    })
  }
}

/// Optional link capability: each matched ping round trip, in monotonic
/// milliseconds, reported from the reader as it is measured. A link that
/// never probes (the dedicated Terminal) does not conform.
@MainActor
protocol MirrorRoundTripLink: AnyObject {
  var onRoundTrip: ((_ at: Int, _ rttMillis: Int) -> Void)? { get set }
}

struct MirrorHomeSelection: Sendable {
  let revision: String
  let current: @Sendable () -> Bool
  let observe: @Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void)?
  let removed: @Sendable () -> Void
  /// The ticket is an authoritative saved Wi-Fi row of the installed Home
  /// binding, not a network or legacy projection that can carry a revision.
  let savedWiFi: @Sendable () -> Bool
  /// Best-effort admission fact for a retry after a transport loss: the exact
  /// saved row is current and the overlay path can run. A stale true costs at
  /// most one bounded attempt.
  let canReconnect: @Sendable () -> Bool

  init(
    revision: String, current: @escaping @Sendable () -> Bool,
    observe: @escaping @Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void)?,
    removed: @escaping @Sendable () -> Void,
    savedWiFi: @escaping @Sendable () -> Bool = { true },
    canReconnect: @escaping @Sendable () -> Bool = { false }
  ) {
    self.revision = revision
    self.current = current
    self.observe = observe
    self.removed = removed
    self.savedWiFi = savedWiFi
    self.canReconnect = canReconnect
  }
}

@MainActor
protocol MirrorTransport: AnyObject {
  /// Open an authenticated, paired LAN session. Send hello first with Mirror
  /// negotiation enabled and automatic Control omitted. Each bounded open binds
  /// its callbacks to this socket and owner, in wire order. Success returns a new
  /// link. A failed open cleans up its own socket.
  func open(
    macId: String, selection: MirrorHomeSelection?, owner: Int,
    onMessage: @escaping @MainActor (MirrorInbound) -> Void,
    onClose: @escaping @MainActor (MirrorGoodbye) -> Void
  ) async throws -> any MirrorLink
}

struct MirrorGoodbye {
  /// The host's own line for the person, shown as written.
  var message: String?
  /// Whether the module may reconnect by itself (sleep, restart, a route
  /// change) or the close is final until the caller connects again.
  var mayReconnect: Bool
  /// True when this link died before the host said anything (read failure,
  /// EOF, protocol error). A host goodbye is always false.
  var transportLost: Bool = false
  var windowClosed: Bool = false
  /// The Mac's reason code from kind 22, kept verbatim (Goodbye, StreamProtocol).
  /// Nil when the goodbye did not decode; an unknown reason stays unknown.
  var hostReason: String? = nil

  /// The close reason this host goodbye names, for the reasons the phone has
  /// copy for. Nil keeps the generic close: an unknown reason is never guessed.
  var closeReason: String? {
    switch hostReason {
    case "quit": return "macQuit"
    case "sleep": return "macSleeping"
    case "restarting": return "macRestarting"
    case "busy": return "busy"
    case "pairingRequired": return "pairingRequired"
    case "update": return "updateRequired"
    case "removed": return "removed"
    case "windowClosed": return "windowClosed"
    // Remote Access or internet access was turned off: the Mac closed on
    // purpose. Keep it apart from `refused`, which is a missing Home route,
    // a blocked route retry or an offer timeout.
    case "remoteOff", "internetOff": return "remoteAccessOff"
    default: return nil
    }
  }
}

/// The HEVC decoder seam. The native HEVC decoder is not in this repo: the
/// view draws through this protocol, and a stub reports no picture until a
/// decoder lands. `requestKeyframe` sends kind 44, at most once a second per
/// interruption, when the picture was interrupted.
protocol MirrorFrameDecoder: AnyObject {
  /// The latest decoded picture's stream size in pixels. Nil: draw nothing.
  var pictureSize: MirrorGeometry.Size? { get }
  /// Monotonic admission counter: a frame admitted after a captured value
  /// carries a sequence at or above it. The control writer uses it as the
  /// local fence so a delayed pre-approval pixel can never arm input.
  var admissionSequence: UInt64 { get }
  /// Feed one kind 0/1 payload. True when a frame came out of it.
  func decode(_ data: Data, kind: MirrorWireKind) -> Bool
  /// A later frame of the same share changed size. Not readiness: the view
  /// applies §5.5 to its current zoom and pan.
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Void)? { get set }
  func requestKeyframe() async
  var onFirstFrame: ((MirrorGeometry.Size) -> Void)? { get set }
}

/// Optional decoder capability: waiting for its own keyframe after a reference
/// loss or at start. The slow-link rule stays silent while it is true: the
/// link is not what froze the picture.
protocol MirrorRecoveryReporting: AnyObject {
  var isWaitingForKeyframe: Bool { get }
}

/// Round 1 stand-in: no decoder, no picture, no drawing. `getViewport()`
/// reports the empty viewport and commands resolve against it, so the zoom
/// model is testable end to end before the decoder lands.
final class UnavailableFrameDecoder: MirrorFrameDecoder {
  var pictureSize: MirrorGeometry.Size? { nil }
  var admissionSequence: UInt64 { 0 }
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
