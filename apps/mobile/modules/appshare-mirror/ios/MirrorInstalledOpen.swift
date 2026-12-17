import Foundation

/// Kind 202, out: the installed catalog ask. Exactly the two keys `action`
/// and `allApps`; no offer, id, page or bundle id ever rides it.
struct MirrorInstalledCatalogRequest: Encodable, Equatable {
  var action = "request"
  var allApps = true
}

/// Kind 202, in: the Mac's one reply to an installed open ask. It echoes the
/// offer and row id of the ask, names a known result and may carry one
/// bounded sentence. It never carries a window, a grant or a picture.
struct MirrorInstalledOpenReply: Decodable, Equatable {
  static let version = 1
  /// The protocol's reply cap (`InstalledChooser.maxReplyBytes`).
  static let maxPayload = 512
  /// The Mac's own note bound (`InstalledChooser.maxNote`).
  static let maxNote = 160

  enum Result: String, Decodable {
    case opened
    case alreadyOpen
    case couldNotOpen
  }

  let version: Int
  let offer: String
  let id: String
  let result: Result
  let note: String?

  /// A bounded payload naming a valid ask: version 1, two canonical nonzero
  /// distinct ids and a known result. A malformed id drops the whole reply; a
  /// long note is cut to the bound.
  static func parse(_ payload: Data) -> MirrorInstalledOpenReply? {
    guard payload.count <= maxPayload,
      let reply = try? JSONDecoder().decode(Self.self, from: payload),
      reply.version == version,
      MirrorMirrorGrant.isNonzeroUUID(reply.offer),
      MirrorMirrorGrant.isNonzeroUUID(reply.id),
      reply.offer != reply.id
    else { return nil }
    return MirrorInstalledOpenReply(
      version: reply.version, offer: reply.offer, id: reply.id, result: reply.result,
      note: reply.note.map { String($0.prefix(maxNote)) })
  }
}

/// Kind 202, in: one payload from the Mac is the installed catalog, an open
/// answer, or neither.
enum MirrorInstalledInbound: Equatable {
  /// A catalog, recognized by its `catalog` key. It answers the installed
  /// list, never an open, so it settles no pending open.
  case catalog
  /// The Mac's answer to an open ask; nil when it is malformed, which settles
  /// that ask as couldNotOpen.
  case open(MirrorInstalledOpenReply?)

  /// Classifies one kind 202 payload. A catalog carries `catalog`; an open
  /// answer carries `version` or `result` and is held to its own bound.
  /// Anything else is ignored, and a malformed answer stays an answer (nil
  /// reply) rather than silence, so the waiting call settles.
  static func parse(_ payload: Data) -> MirrorInstalledInbound? {
    guard let root = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    else { return nil }
    if root.keys.contains("catalog") { return .catalog }
    if root.keys.contains("version") || root.keys.contains("result") {
      return .open(MirrorInstalledOpenReply.parse(payload))
    }
    return nil
  }
}

/// What one open resolves to in JavaScript: a known outcome and the Mac's
/// sentence when it sent one.
struct MirrorInstalledOpenAnswer: Equatable {
  let outcome: String
  let note: String?

  static let couldNotOpen = MirrorInstalledOpenAnswer(outcome: "couldNotOpen", note: nil)

  init(outcome: String, note: String? = nil) {
    self.outcome = outcome
    self.note = note
  }

  init(_ reply: MirrorInstalledOpenReply) {
    outcome = reply.result.rawValue
    note = reply.note
  }
}
