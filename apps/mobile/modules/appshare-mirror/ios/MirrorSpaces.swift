import Foundation

/// Mirror Spaces on the phone: the Mac's desktop offer, the opaque ownership
/// identity a switch is authorized against, and the one switch in flight.
///
/// The Mac publishes its Spaces inside the Mirror grant. This file applies the
/// Mac's own validity rules to that offer and nothing else: a bad offer is no
/// offer, never a closed link. The ownership identity stands for one
/// attachment (connection session, display, control grant); it is minted here
/// and is never the grant itself. Selection is admitted once: no queue, no
/// retry, and an answer that arrives late settles nothing else.
enum MirrorSpacesRules {
  /// `ViewerMirrorState.Spaces.maxCount`.
  static let maxCount = 32

  /// Lowercase 8-4-4-4-12 UUID, the Mac's `WindowPickerMessage.isLowercaseUUID`.
  static func isLowercaseUUID(_ value: String) -> Bool {
    guard value.count == 36, value == value.lowercased(), let parsed = UUID(uuidString: value)
    else { return false }
    return parsed.uuidString.lowercased() == value
  }

  /// Canonical positive UInt64 decimal: digits only, no leading zero, at most
  /// 2^64-1. Compared as text after parsing, never as a Double.
  static func isSpaceID(_ value: String) -> Bool {
    let bytes = value.utf8
    guard !bytes.isEmpty, bytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
      bytes.first != UInt8(ascii: "0"), let number = UInt64(value), number > 0
    else { return false }
    return String(number) == value
  }
}

/// The Mac's Spaces offer for the shown display, after its own rules.
struct MirrorSpacesOffer: Equatable, Decodable {
  let revision: String
  let current: String
  let ids: [String]

  private enum Field: String, CodingKey {
    case revision, current, ids
  }

  init(revision: String, current: String, ids: [String]) {
    self.revision = revision
    self.current = current
    self.ids = ids
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    let revision = try fields.decode(String.self, forKey: .revision)
    let current = try fields.decode(String.self, forKey: .current)
    let ids = try fields.decode([String].self, forKey: .ids)
    guard let offer = MirrorSpacesOffer.valid(revision: revision, current: current, ids: ids)
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .ids, in: fields, debugDescription: "Invalid Spaces offer")
    }
    self = offer
  }

  /// `Spaces.valid`: a lowercase UUID revision, at most 32 unique canonical
  /// ids, and a current desktop that is one of them. Empty ids can never
  /// carry a current one, so the list is non-empty by the current check.
  static func valid(revision: String, current: String, ids: [String]) -> MirrorSpacesOffer? {
    guard MirrorSpacesRules.isLowercaseUUID(revision), ids.count <= MirrorSpacesRules.maxCount,
      Set(ids).count == ids.count, ids.contains(current),
      ids.allSatisfy(MirrorSpacesRules.isSpaceID)
    else { return nil }
    return MirrorSpacesOffer(revision: revision, current: current, ids: ids)
  }
}

/// The identity one switch is authorized against: the connection session,
/// the shared display and the live control grant. Opaque outside this file;
/// it is never the grant.
struct MirrorSpacesAttachment: Equatable {
  let session: String
  let display: String
  let grant: String
}

/// What a tap asked, frozen from the row it displayed.
struct MirrorSpaceRequest: Equatable {
  let ownership: String
  let revision: String
  let space: String
}

/// The owner's answer: sent means dispatch only; a switch is only a later
/// host offer. Stale and unavailable change nothing.
enum MirrorSpaceAdmission: String {
  case sent, stale, unavailable
}

/// The phone's whole Spaces authority for one Mirror session.
struct MirrorSpacesState {
  /// The current offer, only while an attachment holds it.
  private(set) var offer: MirrorSpacesOffer?
  /// The opaque ownership identity of the current attachment.
  private(set) var ownership: String?
  /// The one switch waiting for its write; nil admits the next one.
  private(set) var inFlight: MirrorSpaceRequest?

  private var attachment: MirrorSpacesAttachment?
  private let makeID: () -> String

  init(makeID: @escaping () -> String = { UUID().uuidString.lowercased() }) {
    self.makeID = makeID
  }

  /// Whether a switch could be offered now: a valid offer and an ownership.
  /// The live lease and the whole-display share are the caller's checks.
  var canSelect: Bool { offer != nil && ownership != nil }

  /// Rebind to one attachment. Any field change mints a fresh ownership and
  /// settles the old switch; nil clears both.
  mutating func attach(_ next: MirrorSpacesAttachment?) {
    guard next != attachment else { return }
    attachment = next
    ownership = next.map { _ in makeID() }
    inFlight = nil
  }

  /// The Mac's current offer. A new revision settles the old switch: it
  /// cannot be about the same request any more.
  mutating func publish(_ next: MirrorSpacesOffer?) {
    if next?.revision != offer?.revision { inFlight = nil }
    offer = next
  }

  /// Authorize one switch before its write. Ownership, revision, the current
  /// desktop and one-at-a-time are checked here; the caller adds the live
  /// lease and whole-display checks.
  mutating func begin(
    _ request: MirrorSpaceRequest, attached: Bool, wholeDisplay: Bool
  ) -> MirrorSpaceAdmission {
    guard attached, wholeDisplay, let offer, let ownership else { return .unavailable }
    guard request.ownership == ownership else { return .stale }
    guard request.revision == offer.revision, offer.ids.contains(request.space),
      request.space != offer.current
    else { return .stale }
    guard inFlight == nil else { return .stale }
    inFlight = request
    return .sent
  }

  /// Settle exactly the switch this answer belongs to; a late answer for an
  /// older request changes nothing.
  mutating func settle(_ request: MirrorSpaceRequest) {
    if inFlight == request { inFlight = nil }
  }

  /// No offer, no ownership, no switch.
  mutating func clear() {
    attachment = nil
    ownership = nil
    inFlight = nil
    offer = nil
  }
}

/// Kind 28 `TrackpadGesture` for one exact switch: the Mac's own field names,
/// only the fields this gesture uses.
struct MirrorSpaceGesture: Encodable, Equatable {
  let gesture: String
  let space: String
  let spaceRevision: String

  init(space: String, revision: String) {
    self.gesture = "selectSpace"
    self.space = space
    self.spaceRevision = revision
  }

  func payload() -> Data? {
    try? JSONEncoder().encode(self)
  }
}
