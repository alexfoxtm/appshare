import Foundation

/// The Mac's answer to an explicit control ask, inside
/// `ViewerMirrorState.mirror` (`controlConsent`). One closed object: unknown
/// keys, a wrong version, a missing request or a request that is not a
/// nonzero canonical UUID reject the whole catalog rather than granting
/// something adjacent.
struct MirrorControlConsent: Decodable, Equatable {
  enum Phase: String, Decodable, Equatable {
    case offered, pending, granted
  }

  let version: Int
  let phase: Phase
  let request: String?

  private struct Field: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    let keys = Set(fields.allKeys.map(\.stringValue))
    func key(_ name: String) -> Field { Field(stringValue: name) }
    guard let version = try? fields.decode(Int.self, forKey: key("version")), version == 1,
      let raw = try? fields.decode(String.self, forKey: key("phase")),
      let phase = Phase(rawValue: raw)
    else {
      throw DecodingError.dataCorruptedError(
        forKey: key("version"), in: fields, debugDescription: "Invalid control consent")
    }
    let request: String?
    if keys.contains("request") {
      request = try fields.decode(String.self, forKey: key("request"))
    } else {
      request = nil
    }
    switch phase {
    case .offered:
      guard keys == ["version", "phase"], request == nil else {
        throw DecodingError.dataCorruptedError(
          forKey: key("phase"), in: fields, debugDescription: "Offered control consent carries no request")
      }
    case .pending, .granted:
      guard keys == ["version", "phase", "request"], let request,
        MirrorMirrorGrant.isNonzeroUUID(request)
      else {
        throw DecodingError.dataCorruptedError(
          forKey: key("request"), in: fields, debugDescription: "Invalid control request")
      }
    }
    self.version = version
    self.phase = phase
    self.request = request
  }

  /// A grant carries a live input scope only when it says granted; offered
  /// and pending must not smuggle one, and no scope may collide with a
  /// correlated identity (request, picture or display).
  func agrees(controlScope: String?, pictureScope: String?, display: String? = nil) -> Bool {
    if let request, request == pictureScope { return false }
    switch phase {
    case .offered, .pending: return controlScope == nil
    case .granted:
      guard let controlScope, let request, MirrorMirrorGrant.isNonzeroUUID(controlScope),
        controlScope != request, controlScope != pictureScope,
        display.map({ controlScope != $0 }) ?? true
      else { return false }
      return true
    }
  }
}

/// What the control offer currently lets this connection do. `sourceState`
/// is the only value JavaScript sees; the rest stays native.
enum MirrorControlPhase: Equatable {
  case unavailable
  case available
  case pending
  case waitingForFrame
  case active
  case paused

  var sourceState: String? {
    switch self {
    case .unavailable, .paused: return nil
    case .available: return "available"
    case .pending, .waitingForFrame: return "pending"
    case .active: return "active"
    }
  }
}

/// One consumed Mac approval: the request that was approved, the exact
/// display and picture it belongs to, the fresh input scope, and the ingress
/// admission fence captured when the approval arrived. `armed` flips only
/// after a frame admitted past that fence has actually been assigned to the
/// visible surface. `epoch` is the session's irreversible input revision:
/// raising it retires this lease for good. `focusId`/`presentation` pin the
/// lease to the route focus and mounted view that earned it.
struct MirrorControlLease: Equatable {
  let request: String
  let display: String
  let picture: MirrorPictureGrantTag
  let controlScope: String
  /// The exact pending generation N between R and the grant, and the grant
  /// generation A that carried C. R, N, A, D, P and C are distinct nonzero
  /// identities; a changed A retires the lease like a changed C.
  let pendingGeneration: String
  let grantedGeneration: String
  let fence: UInt64
  let epoch: UInt64
  let focusId: String?
  var presentation: UUID?
  /// A dedicated v2 window picture. Then `controlScope` is the window's
  /// `pictureScope` and `display` is empty: no desktop authority is involved.
  var singleWindow = false
  var armed = false
}

/// A closed read of the control part of one kind 2. Every field the decision
/// uses is copied here once; no later code re-reads a newer catalog.
struct MirrorControlOffer: Equatable {
  let generation: String
  let phase: MirrorControlConsent.Phase
  let request: String?
  let display: String
  let picture: String
  let controlScope: String?
  let canControl: Bool
  let inputPaused: Bool
  let automaticControl: Bool
  let singleWindow: Bool
  let scopedWindow: Bool
  let desktopActive: Bool
  let windowsEmpty: Bool
  let mirrorActive: Bool
  let offersMirror: Bool
}

/// `ViewerMirrorState.controlHold`: why a live picture has no control offer.
enum MirrorControlHold: String {
  /// Another paired device has control; this device's own touch may claim it.
  case taken
  /// The person at the Mac stopped control for this connection.
  case stopped
}

enum MirrorControlWire {
  /// The hold this list carries. It means something only on the full desktop
  /// this connection could control, and only without a decision; an unknown
  /// code is no hold.
  static func hold(_ list: MirrorWindowList) -> MirrorControlHold? {
    guard list.locked != true, list.offConsole != true, list.scopedWindow == true,
      list.isDesktopActive, list.windows.isEmpty,
      let modes = list.viewerModes, modes.active == "mirror", modes.offersMirror,
      modes.terminalConsent == nil, modes.singleWindow == nil, !modes.offered.contains("terminal"),
      MirrorMirrorGrant.isNonzeroUUID(modes.generation), let mirror = modes.mirror,
      mirror.valid, mirror.controlScope == nil, mirror.controlConsent == nil,
      mirror.automaticControl != true, let picture = mirror.pictureScope,
      modes.generation != mirror.display, modes.generation != picture
    else { return nil }
    return mirror.controlHold.flatMap(MirrorControlHold.init(rawValue:))
  }

  /// The offer this list carries, or nil when the list is not one this
  /// connection may control: locked or off-console, unscoped or windowed,
  /// no Mirror activation, an invalid grant, or no consent object at all.
  static func offer(_ list: MirrorWindowList) -> MirrorControlOffer? {
    guard list.locked != true, list.offConsole != true, list.scopedWindow == true,
      let modes = list.viewerModes, modes.active == "mirror", modes.offersMirror,
      // One feature at a time: a sibling Terminal consent or a Terminal entry
      // in the offered list is a mixed catalog, never a Mirror grant.
      modes.terminalConsent == nil, !modes.offered.contains("terminal"),
      MirrorMirrorGrant.isNonzeroUUID(modes.generation), let mirror = modes.mirror,
      mirror.valid, let consent = mirror.controlConsent, let picture = mirror.pictureScope,
      mirror.display != picture, modes.generation != mirror.display, modes.generation != picture
    else { return nil }
    return MirrorControlOffer(
      generation: modes.generation, phase: consent.phase, request: consent.request,
      display: mirror.display, picture: picture, controlScope: mirror.controlScope,
      canControl: mirror.canControl, inputPaused: mirror.inputPaused == true,
      automaticControl: mirror.automaticControl == true,
      singleWindow: modes.singleWindow != nil, scopedWindow: true,
      desktopActive: list.isDesktopActive, windowsEmpty: list.windows.isEmpty,
      mirrorActive: true, offersMirror: true)
  }

  /// A deliberate ask needs the exact shape the Mac promises to answer: a
  /// full desktop, one display, a live picture and no scope yet.
  static func mayAsk(_ offer: MirrorControlOffer) -> Bool {
    offer.phase == .offered && offer.canControl && !offer.inputPaused
      && offer.generation != offer.display && offer.generation != offer.picture
      && !offer.automaticControl && !offer.singleWindow && offer.controlScope == nil
      && offer.scopedWindow && offer.desktopActive && offer.windowsEmpty
  }

  /// The pending or granted list must still describe the exact ask: same
  /// request, display and picture, and the same closed full-desktop shape.
  static func agrees(
    _ offer: MirrorControlOffer, request: String, display: String, picture: String
  ) -> Bool {
    let shape =
      offer.request == request && offer.display == display && offer.picture == picture
      && request != display && request != picture && request != offer.generation
      && offer.canControl && !offer.inputPaused && !offer.automaticControl
      && !offer.singleWindow && offer.scopedWindow && offer.desktopActive
      && offer.windowsEmpty && offer.mirrorActive && offer.offersMirror
    guard shape else { return false }
    // A live scope is one fresh nonzero identity: not the request, the
    // display, the picture or the offer generation it was minted beside.
    if let scope = offer.controlScope {
      guard MirrorMirrorGrant.isNonzeroUUID(scope), scope != request,
        scope != display, scope != picture, scope != offer.generation
      else { return false }
    }
    return true
  }

  /// The same full-desktop decision target when the host does not echo the
  /// request (an offered catalog): display, picture and shape, no scope.
  static func targets(_ offer: MirrorControlOffer, display: String, picture: String) -> Bool {
    offer.display == display && offer.picture == picture && offer.controlScope == nil
      && offer.canControl && !offer.inputPaused && !offer.automaticControl
      && !offer.singleWindow && offer.scopedWindow && offer.desktopActive
      && offer.windowsEmpty && offer.mirrorActive && offer.offersMirror
  }
}

/// USB HID usages the control writer sends, and the modifier bits the host's
/// `InputEvent` uses (`NSEvent.ModifierFlags` raw values on the Mac side).
enum MirrorHID {
  static let returnKey: UInt32 = 40
  static let escape: UInt32 = 41
  static let backspace: UInt32 = 42
  static let tab: UInt32 = 43
  static let home: UInt32 = 74
  static let pageUp: UInt32 = 75
  static let forwardDelete: UInt32 = 76
  static let end: UInt32 = 77
  static let pageDown: UInt32 = 78
  static let rightArrow: UInt32 = 79
  static let leftArrow: UInt32 = 80
  static let downArrow: UInt32 = 81
  static let upArrow: UInt32 = 82

  /// The compact key row's fixed set: Esc, Tab, the four arrows, Return,
  /// forward Delete, Home, End, Page Up and Page Down. The row sends nothing
  /// outside it.
  static let rowUsages: Set<UInt32> = [
    returnKey, escape, tab, rightArrow, leftArrow, downArrow, upArrow,
    forwardDelete, home, end, pageUp, pageDown,
  ]

  /// USB HID 0x3A-0x45: F1 through F12.
  static let functionUsages: Set<UInt32> = Set((58...69).map { UInt32($0) })

  static let space: UInt32 = 44

  /// The strip's shortcut letters (C, V, X, Z, A, S, F, T, W, Q, N; HID a=4
  /// through z=29) plus space. They ride only with a modifier: see `admitsKey`.
  static let shortcutUsages: Set<UInt32> = [6, 25, 27, 29, 4, 22, 9, 23, 26, 20, 17, space]

  /// The command strip's set: the row, the function keys and the shortcut
  /// letters. A sticky modifier rides the event's modifier field, never a
  /// usage of its own.
  static let commandUsages: Set<UInt32> =
    rowUsages.union(functionUsages).union(shortcutUsages)

  static let shift: UInt32 = 1 << 17
  static let control: UInt32 = 1 << 18
  static let option: UInt32 = 1 << 19
  static let command: UInt32 = 1 << 20

  static let modifierMask: UInt32 = shift | control | option | command

  /// Whether a modifier field is exactly inside the schema's mask.
  static func admitsModifiers(_ modifiers: UInt32) -> Bool {
    modifiers & ~modifierMask == 0
  }

  /// One command key's full admission: a command usage, a modifier field
  /// inside the mask, and at least one modifier on a shortcut key. A bare
  /// letter or space is typing, which the keyboard owns.
  static func admitsKey(_ hidUsage: UInt32, modifiers: UInt32) -> Bool {
    guard commandUsages.contains(hidUsage), admitsModifiers(modifiers) else { return false }
    return !shortcutUsages.contains(hidUsage) || modifiers != 0
  }
}

extension MirrorViewerModeRequest {
  /// The one deliberate ask: false keeps an older parser view-only, and the
  /// marker is what a consent-capable Mac answers.
  static func controlAsk(generation: String, display: String) -> MirrorViewerModeRequest {
    MirrorViewerModeRequest(
      generation: generation, mode: "mirror", display: display, control: false,
      mirrorControlConsent: 1)
  }

  /// Stop or cancel: no marker, so it can never be read as a new ask.
  static func controlStop(generation: String, display: String) -> MirrorViewerModeRequest {
    MirrorViewerModeRequest(
      generation: generation, mode: "mirror", display: display, control: false)
  }
}

/// One pointer press or keyboard action under the lease captured when it
/// started. The session rechecks that lease at enqueue and again at write
/// commit; a delayed event never resolves against a newer grant.
@MainActor
final class MirrorControlStroke {
  let lease: MirrorControlLease
  private let write: (MirrorInput, Bool) -> Void
  /// Committed text, paced by the session; nil for strokes that never type.
  private let writeText: (([MirrorInput]) -> Void)?
  private let finish: () -> Void
  private(set) var isOpen = true

  init(
    lease: MirrorControlLease, write: @escaping (MirrorInput, Bool) -> Void,
    writeText: (([MirrorInput]) -> Void)? = nil, finish: @escaping () -> Void
  ) {
    self.lease = lease
    self.write = write
    self.writeText = writeText
    self.finish = finish
  }

  func send(_ event: MirrorInput, tapRelease: Bool = false) {
    guard isOpen else { return }
    write(event, tapRelease)
  }

  /// One committed string as ordered events; the session paces it and drops
  /// what is left when this stroke's lease or keyboard lifetime ends.
  func send(committedText events: [MirrorInput]) {
    guard isOpen, !events.isEmpty else { return }
    writeText?(events)
  }

  func end() {
    guard isOpen else { return }
    isOpen = false
    finish()
  }
}
