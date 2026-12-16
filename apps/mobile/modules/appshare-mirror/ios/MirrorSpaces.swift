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

  /// A nonzero lowercase UUID, the shape of every live control scope:
  /// `MirrorMirrorGrant.isNonzeroUUID` without the transport dependency.
  static func isNonzeroUUID(_ value: String) -> Bool {
    isLowercaseUUID(value) && value != "00000000-0000-0000-0000-000000000000"
  }
}

/// The Mac's Spaces offer for the shown display, after its own rules.
struct MirrorSpacesOffer: Equatable, Decodable {
  let revision: String
  let current: String
  let ids: [String]
  /// The Mac marks a viewer whose live control grant may switch desktops
  /// (`consentSwitch: 1`). Absent from an older Mac, which then gets no row:
  /// it would drop the tap silently.
  let consentSwitch: Bool

  private enum Field: String, CodingKey {
    case revision, current, ids, consentSwitch
  }

  init(revision: String, current: String, ids: [String], consentSwitch: Bool = false) {
    self.revision = revision
    self.current = current
    self.ids = ids
    self.consentSwitch = consentSwitch
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    let revision = try fields.decode(String.self, forKey: .revision)
    let current = try fields.decode(String.self, forKey: .current)
    let ids = try fields.decode([String].self, forKey: .ids)
    // A malformed marker is no marker, never a rejected offer.
    let consent = (try? fields.decodeIfPresent(Int.self, forKey: .consentSwitch)) == 1
    guard let offer = MirrorSpacesOffer.valid(
      revision: revision, current: current, ids: ids, consentSwitch: consent)
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .ids, in: fields, debugDescription: "Invalid Spaces offer")
    }
    self = offer
  }

  /// `Spaces.valid`: a lowercase UUID revision, at most 32 unique canonical
  /// ids, and a current desktop that is one of them. Empty ids can never
  /// carry a current one, so the list is non-empty by the current check.
  static func valid(
    revision: String, current: String, ids: [String], consentSwitch: Bool = false
  ) -> MirrorSpacesOffer? {
    guard MirrorSpacesRules.isLowercaseUUID(revision), ids.count <= MirrorSpacesRules.maxCount,
      Set(ids).count == ids.count, ids.contains(current),
      ids.allSatisfy(MirrorSpacesRules.isSpaceID)
    else { return nil }
    return MirrorSpacesOffer(
      revision: revision, current: current, ids: ids, consentSwitch: consentSwitch)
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

/// What one control offer says about a switch this phone sent, reduced to the
/// fields the rules read. The session adapts its own offer type, so the rules
/// stay testable without the session.
struct MirrorSpaceConsentFacts: Equatable {
  enum Phase: String, Equatable {
    case offered, pending, granted
  }

  let phase: Phase
  let request: String?
  let scope: String?
  let generation: String?
  let display: String
  let picture: String
}

/// The Mac's answer to one admitted desktop switch.
enum MirrorSpaceSwitchAnswer: Equatable {
  /// No switch is waiting.
  case none
  /// A repeat of the grant the lease still holds: nothing changed.
  case unchanged
  /// The same request, display and picture with no scope: the Mac is switching.
  case switching
  /// The same request, display and picture with a fresh scope: the lease
  /// renews under the pending generation the Mac showed.
  case renewed(scope: String, generation: String, pending: String)
  /// Wrong identity, impossible order or the 12 s bound: control ends as today.
  case ended
}

/// What the phone's own 12 s bound should do when it fires.
enum MirrorSpaceTimeout: Equatable {
  /// No switch was waiting.
  case none
  /// The Mac never showed the switch running and still grants the exact
  /// lease: it refused the tap, so only the wait is forgotten.
  case forget
  /// End the switch and withdraw or close: the Mac may still hold a grant
  /// this phone can no longer trust.
  case retire
}

/// One switch this phone sent under its live whole-display lease, waiting for
/// the Mac. Frozen at the write: only the exact request, display and picture it
/// was sent under can answer it.
struct MirrorSpaceSwitch: Equatable {
  /// The Mac bounds its own switch at 10 s; the phone gives it two more.
  static let wait: Duration = .seconds(12)
  let request: String
  let display: String
  let picture: String
  /// The live scope the switch was sent under.
  let scope: String
  /// The grant generation the switch was sent under.
  let generation: String
  let space: String
  let deadline: ContinuousClock.Instant

  init(
    request: String, display: String, picture: String, scope: String, generation: String,
    space: String, now: ContinuousClock.Instant
  ) {
    self.request = request
    self.display = display
    self.picture = picture
    self.scope = scope
    self.generation = generation
    self.space = space
    self.deadline = now + Self.wait
  }
}

/// The phone's whole Spaces authority for one Mirror session.
struct MirrorSpacesState {
  /// The current offer, only while an attachment holds it.
  private(set) var offer: MirrorSpacesOffer?
  /// The opaque ownership identity of the current attachment.
  private(set) var ownership: String?
  /// The one switch waiting for its write; nil admits the next one.
  private(set) var inFlight: MirrorSpaceRequest?
  /// Our sent switch, from the write until the Mac renews or ends it.
  private(set) var switchWait: MirrorSpaceSwitch?
  /// The Mac showed our switch running; its pending generation, when listed.
  private(set) var switchPending: String?
  /// Input is off during our switch while the lease and the attachment stay.
  private(set) var suspended = false
  /// The desktop our switch is leaving for, kept past the renewal until the
  /// frame that shows the new desktop is drawn.
  private(set) var switchMark: String?

  private var attachment: MirrorSpacesAttachment?
  private let makeID: () -> String

  init(makeID: @escaping () -> String = { UUID().uuidString.lowercased() }) {
    self.makeID = makeID
  }

  /// Whether a switch could be offered now: an offer the Mac marked for this
  /// viewer, an ownership, and no switch already running. The live lease and
  /// the whole-display share are the caller's checks.
  var canSelect: Bool { offer?.consentSwitch == true && ownership != nil && !suspended }

  /// The desktop a running switch is leaving for, once the Mac showed it; a
  /// renewed switch keeps it until the new desktop is drawn.
  var switchingSpace: String? { suspended ? switchWait?.space : switchMark }

  /// Rebind to one attachment. Any field change mints a fresh ownership and
  /// settles the old switch; nil clears both. A renewed switch changes the
  /// grant while its mark must still last until the frame.
  mutating func attach(_ next: MirrorSpacesAttachment?) {
    guard next != attachment else { return }
    attachment = next
    ownership = next.map { _ in makeID() }
    inFlight = nil
    let mark = switchMark
    endSwitch()
    if next != nil { switchMark = mark }
  }

  /// The Mac's current offer. A new revision settles the old tap: it cannot be
  /// about the same request any more. A sent switch is not a tap: it waits for
  /// its own answer. A list with no desktops during our switch keeps the last
  /// offer, so the row and its mark do not blink out.
  mutating func publish(_ next: MirrorSpacesOffer?) {
    if next?.revision != offer?.revision { inFlight = nil }
    if next == nil && (switchWait != nil || switchMark != nil) { return }
    offer = next
  }

  /// The frame that shows the renewed desktop was drawn: the mark is done.
  mutating func frameDrawn() {
    switchMark = nil
  }

  /// Authorize one switch before its write. Ownership, revision, the current
  /// desktop and one-at-a-time are checked here; the caller adds the live
  /// lease and whole-display checks.
  mutating func begin(
    _ request: MirrorSpaceRequest, attached: Bool, wholeDisplay: Bool
  ) -> MirrorSpaceAdmission {
    guard attached, wholeDisplay, let offer, let ownership, offer.consentSwitch, !suspended,
      switchWait == nil
    else { return .unavailable }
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

  /// Record the switch the write committed. One at a time, like the tap.
  mutating func expect(_ next: MirrorSpaceSwitch) {
    guard switchWait == nil else { return }
    switchWait = next
    switchPending = nil
    suspended = false
    switchMark = next.space
  }

  /// The Mac's answer to our switch, or none when no switch is waiting.
  mutating func observeSwitch(
    _ facts: MirrorSpaceConsentFacts, now: ContinuousClock.Instant
  ) -> MirrorSpaceSwitchAnswer {
    guard let wait = switchWait else { return .none }
    if now >= wait.deadline {
      endSwitch()
      return .ended
    }
    guard facts.request == wait.request, facts.display == wait.display,
      facts.picture == wait.picture
    else {
      endSwitch()
      return .ended
    }
    switch facts.phase {
    case .offered:
      endSwitch()
      return .ended
    case .pending:
      // Pending is the switch marker: the Mac suspended the grant and no
      // scope is live. A pending that still carries one is not a suspension.
      guard facts.scope == nil else {
        endSwitch()
        return .ended
      }
      switchPending = facts.generation
      suspended = true
      return .switching
    case .granted:
      guard let scope = facts.scope, let generation = facts.generation else {
        endSwitch()
        return .ended
      }
      if scope == wait.scope {
        // The grant we already hold, repeated; only a new generation is a
        // replacement this switch never asked for.
        guard generation == wait.generation else {
          endSwitch()
          return .ended
        }
        return .unchanged
      }
      // The ordered proof: pending first, then the same request with C2.
      guard let pending = switchPending else {
        endSwitch()
        return .ended
      }
      // The mark outlives the renewal: only the frame that shows the new
      // desktop may clear it.
      switchWait = nil
      switchPending = nil
      suspended = false
      return .renewed(scope: scope, generation: generation, pending: pending)
    }
  }

  /// The phone's 12 s bound fired. A Mac that never showed the switch running
  /// and still grants the exact lease refused the tap silently: nothing was
  /// consumed, so only the wait is forgotten. After a pending, or with the
  /// grant gone, the lease is no longer trustworthy.
  mutating func expireSwitch(stillGranted: Bool) -> MirrorSpaceTimeout {
    guard switchWait != nil else { return .none }
    let sawPending = switchPending != nil
    endSwitch()
    return !sawPending && stillGranted ? .forget : .retire
  }

  /// Forget the switch without touching the offer or the attachment.
  mutating func endSwitch() {
    switchWait = nil
    switchPending = nil
    suspended = false
    switchMark = nil
  }

  /// No offer, no ownership, no switch.
  mutating func clear() {
    attachment = nil
    ownership = nil
    inFlight = nil
    endSwitch()
    offer = nil
  }
}

/// Kind 28 `TrackpadGesture` for one exact switch: the Mac's own field names,
/// only the fields this gesture uses. The live scope stamps it like every
/// other control event; without one nothing is encoded.
struct MirrorSpaceGesture: Encodable, Equatable {
  let gesture: String
  let space: String
  let spaceRevision: String
  let scopedWindowSwitch: String

  init?(space: String, revision: String, scopedWindowSwitch: String) {
    guard MirrorSpacesRules.isNonzeroUUID(scopedWindowSwitch) else { return nil }
    self.gesture = "selectSpace"
    self.space = space
    self.spaceRevision = revision
    self.scopedWindowSwitch = scopedWindowSwitch
  }

  func payload() -> Data? {
    try? JSONEncoder().encode(self)
  }
}
