import Foundation

/// The dedicated files link's wire subset: the exact Hello, the list answer that
/// grants it, and the device-to-host upload frames of kind 209. Nothing here
/// opens a socket or touches a picker, so the offline probe can compile this
/// file alone.
enum HomeFilesLimits {
  /// The Mac's own limit for one uploaded file.
  static let maxFileSize: UInt64 = 2 << 30
  static let maxFiles = 50
  /// The Mac's declared batch limit; picks bound their staging by it too.
  static let maxBatchSize: UInt64 = 4 << 30
  static let chunkSize = 65_536
  static let maxControlPayloadBytes = 2_048
  static let maxDevicePayloadBytes = 2_048
  static let tokenLength = 36
  static let chunkHeaderBytes = 1 + tokenLength + 8
  /// The Mac grants 64 KiB; the sender never lets more than this be in flight.
  static let maxWindowBytes: UInt64 = 4 * UInt64(chunkSize)
  /// The Mac admits two offers a second across all devices; one every 0.55 s stays under it.
  static let offerSpacing: TimeInterval = 0.55
  /// The Mac's own offer and idle limits.
  static let offerTimeout: TimeInterval = 60
  static let transferIdleTimeout: TimeInterval = 30
  /// An unlocked list without a grant shows "not allowed" after this; a grant still wins later.
  static let notAllowedHint: TimeInterval = 2
  /// An unlocked list without `hostFileReceive`/`filesOnly` answers is an older Mac.
  static let supportDeadline: TimeInterval = 3
  static let maxNameBytes = 255
  static let maxExtensionBytes = 16
  static let fallbackName = "File"
}

enum HomeFilesLink: String, Equatable {
  case connecting, ready
  case notAllowed = "not-allowed"
  case locked, unreachable, outdated
  case blockedByMirror = "blocked-by-mirror"
  case blockedByTerminal = "blocked-by-terminal"
  case closed
}

enum HomeFilesItemState: String, Equatable {
  case preparing, ready, sending, sent, failed, unconfirmed
}

enum HomeFilesItemReason: String, Equatable, Error {
  case unreadable, changed
  case tooLarge = "too-large"
  case refused
  case noAnswer = "no-answer"
}

enum HomeFilesStop: String, Equatable {
  case cancelled
  case stoppedOnMac = "stopped-on-mac"
  case lost, locked
  case notAllowed = "not-allowed"
  case noRoom = "no-room"
  case cantSave = "cant-save"
  case busy, background
  case rateLimited = "rate-limited"
}

/// The exact kind 23 Hello of a files-only link: the four ordinary values,
/// `fileSend`, `uploadGrantBinding` and `filesOnly`. It carries no viewer
/// feature, so the Mac can never treat it as a viewer, picker or input
/// successor. Sorted keys make the bytes deterministic for the probe.
struct HomeFilesHello: Encodable, Equatable {
  var appVersion: String?
  var build: String?
  var protocolVersion: Int = 1
  var device: String?
  let fileSend = 1
  let uploadGrantBinding = 1
  let filesOnly = 1

  enum CodingKeys: String, CodingKey {
    case appVersion, build, device, fileSend, uploadGrantBinding, filesOnly
    case protocolVersion = "protocol"
  }

  /// Exactly the fields this Hello may carry; the probe checks the encoded set.
  static let fieldNames: Set<String> = [
    "appVersion", "build", "protocol", "device", "fileSend", "uploadGrantBinding", "filesOnly",
  ]

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(self)
  }
}

/// The parts of the Mac's window list a files link reads. Unknown keys are
/// ignored: this is the Mac's general catalog, not a files-only envelope.
struct HomeFilesList: Decodable, Equatable {
  var macName: String?
  var protocolVersion: Int?
  var locked: Bool?
  var offConsole: Bool?
  var hostFileReceive: Int?
  var uploadGrant: String?
  var filesOnly: Int?

  enum CodingKeys: String, CodingKey {
    case macName, locked, offConsole, hostFileReceive, uploadGrant, filesOnly
    case protocolVersion = "protocol"
  }

  static func parse(_ data: Data) -> HomeFilesList? {
    try? JSONDecoder().decode(Self.self, from: data)
  }

  /// The exact grant. The Mac writes UUID's native uppercase; either case is
  /// accepted only in the canonical 36-character dashed form.
  var grant: UUID? {
    guard let uploadGrant, uploadGrant.count == 36, let id = UUID(uuidString: uploadGrant),
      uploadGrant.lowercased() == id.uuidString.lowercased()
    else { return nil }
    return id
  }

  var isLocked: Bool { locked == true }
  var supportsFiles: Bool { hostFileReceive == 1 }
  /// Positive proof that this Mac knows the files-only class.
  var answersFilesOnly: Bool { filesOnly == 1 }
}

/// One upload offer, as the Mac's `FileTransfer.Offer` decodes it.
struct HomeFilesOffer: Codable, Equatable {
  let id: String
  let name: String
  let size: UInt64
  let sha256: String
  let mimeType: String?
  let uploadGrant: UUID?

  init(id: String, name: String, size: UInt64, sha256: String, mimeType: String?, uploadGrant: UUID?) {
    self.id = id
    self.name = name
    self.size = size
    self.sha256 = sha256
    self.mimeType = mimeType
    self.uploadGrant = uploadGrant
  }

  var isValid: Bool {
    HomeFilesWire.isValidToken(id) && HomeFilesWire.validName(name)
      && size <= HomeFilesLimits.maxFileSize && HomeFilesWire.isValidSHA256(sha256)
      && HomeFilesWire.sanitizeMimeType(mimeType) == mimeType
  }
}

struct HomeFilesChunk: Equatable {
  let id: String
  let offset: UInt64
  let data: Data

  var isValid: Bool {
    HomeFilesWire.isValidToken(id) && !data.isEmpty && data.count <= HomeFilesLimits.chunkSize
      && offset <= HomeFilesLimits.maxFileSize
      && UInt64(data.count) <= HomeFilesLimits.maxFileSize - offset
  }
}

/// The Mac's accept: its window is how many bytes may be in flight.
struct HomeFilesAccept: Decodable, Equatable {
  let id: String
  let window: UInt64?

  var isValid: Bool {
    guard HomeFilesWire.isValidToken(id) else { return false }
    if let window, window == 0 || window > HomeFilesLimits.maxWindowBytes * 4 { return false }
    return true
  }
}

struct HomeFilesAck: Decodable, Equatable {
  let id: String
  let received: UInt64

  var isValid: Bool {
    HomeFilesWire.isValidToken(id) && received <= HomeFilesLimits.maxFileSize
  }
}

/// The Mac's saved-file receipt. Its path is only trusted when every component
/// is a plain name and the file name is one the Mac could have written.
struct HomeFilesReceipt: Decodable, Equatable {
  let id: String
  let verified: Bool
  let savedFolder: String
  let savedName: String

  var path: String? {
    let components = savedFolder.split(separator: "/", omittingEmptySubsequences: false)
    guard verified, components.count >= 2, components.first == "",
      components.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
      !savedFolder.utf8.contains(0), HomeFilesWire.validName(savedName)
    else { return nil }
    return savedFolder + "/" + savedName
  }
}

struct HomeFilesCancel: Codable, Equatable {
  let id: String
  let reason: String

  var isValid: Bool {
    HomeFilesWire.isValidToken(id) && !reason.isEmpty && reason.utf8.count <= 64
      && reason.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
  }
}

/// Device-to-host upload frames (op 13–18 of kind 209).
enum HomeFilesOutbound: Equatable {
  case offer(HomeFilesOffer)
  case chunk(HomeFilesChunk)
  case cancel(HomeFilesCancel)

  enum Op: UInt8 { case offer = 13, accept, chunk, ack, complete, cancel }

  var id: String {
    switch self {
    case .offer(let value): value.id
    case .chunk(let value): value.id
    case .cancel(let value): value.id
    }
  }

  func encoded() -> Data? {
    switch self {
    case .offer(let offer):
      guard offer.isValid else { return nil }
      return HomeFilesWire.control(.offer, offer)
    case .chunk(let chunk):
      guard chunk.isValid else { return nil }
      var data = Data([Op.chunk.rawValue])
      data.append(contentsOf: chunk.id.utf8)
      data.appendBigEndian(chunk.offset)
      data.append(chunk.data)
      return data
    case .cancel(let cancel):
      guard cancel.isValid else { return nil }
      return HomeFilesWire.control(.cancel, cancel)
    }
  }
}

/// Host-to-device upload frames (op 14–18 of kind 209). The host never sends
/// an offer or a chunk in this direction.
enum HomeFilesInbound: Equatable {
  case accept(HomeFilesAccept)
  case ack(HomeFilesAck)
  case complete(HomeFilesReceipt)
  case cancel(HomeFilesCancel)

  var id: String {
    switch self {
    case .accept(let value): value.id
    case .ack(let value): value.id
    case .complete(let value): value.id
    case .cancel(let value): value.id
    }
  }

  static func parse(_ data: Data) -> HomeFilesInbound? {
    guard let first = data.first, let op = HomeFilesOutbound.Op(rawValue: first),
      data.count <= HomeFilesLimits.maxControlPayloadBytes
    else { return nil }
    let json = Data(data.dropFirst())
    switch op {
    case .accept:
      guard let value = try? JSONDecoder().decode(HomeFilesAccept.self, from: json), value.isValid
      else { return nil }
      return .accept(value)
    case .ack:
      guard let value = try? JSONDecoder().decode(HomeFilesAck.self, from: json), value.isValid
      else { return nil }
      return .ack(value)
    case .complete:
      guard let value = try? JSONDecoder().decode(HomeFilesReceipt.self, from: json),
        value.path != nil
      else { return nil }
      return .complete(value)
    case .cancel:
      guard let value = try? JSONDecoder().decode(HomeFilesCancel.self, from: json),
        value.isValid
      else { return nil }
      return .cancel(value)
    case .offer, .chunk:
      return nil
    }
  }
}

/// The pure sender state for one item: offer → accepted window → chunks →
/// acknowledged bytes → receipt. Ported from the Mac's `FileSendSession` so
/// both ends agree on what a valid ack, window and completion are.
struct HomeFilesSender: Equatable {
  enum Phase: Equatable {
    case offered
    case sending
    case completed
    case cancelled(String)
  }

  let offer: HomeFilesOffer
  private(set) var phase: Phase = .offered
  private(set) var sentOffset: UInt64 = 0
  private(set) var ackedOffset: UInt64 = 0
  private(set) var windowBytes: UInt64 = HomeFilesLimits.maxWindowBytes
  let startedAt: TimeInterval
  private(set) var lastActivityAt: TimeInterval

  init?(offer: HomeFilesOffer, now: TimeInterval) {
    guard offer.isValid else { return nil }
    self.offer = offer
    startedAt = now
    lastActivityAt = now
  }

  var id: String { offer.id }
  var isActive: Bool {
    switch phase {
    case .offered, .sending: return true
    case .completed, .cancelled: return false
    }
  }
  /// The last piece may have left: a receipt is the only way back to certainty.
  var lastPieceMayHaveLeft: Bool {
    offer.size == 0 || sentOffset == offer.size
  }

  mutating func onAccept(_ accept: HomeFilesAccept, now: TimeInterval) -> Bool {
    guard phase == .offered, accept.isValid, accept.id == offer.id else { return false }
    if let requested = accept.window {
      windowBytes = min(max(UInt64(HomeFilesLimits.chunkSize), requested), HomeFilesLimits.maxWindowBytes)
    } else {
      windowBytes = HomeFilesLimits.maxWindowBytes
    }
    phase = .sending
    lastActivityAt = now
    return true
  }

  /// The next sequential byte range the window allows, or nil.
  func nextChunkRange() -> Range<UInt64>? {
    guard phase == .sending, sentOffset < offer.size, sentOffset >= ackedOffset,
      sentOffset - ackedOffset < windowBytes
    else { return nil }
    let remaining = offer.size - sentOffset
    let windowRoom = windowBytes - (sentOffset - ackedOffset)
    let length = min(UInt64(HomeFilesLimits.chunkSize), min(remaining, windowRoom))
    guard length > 0 else { return nil }
    return sentOffset..<(sentOffset + length)
  }

  mutating func noteChunkSent(endOffset: UInt64, now: TimeInterval) -> Bool {
    _ = now
    guard phase == .sending, endOffset > sentOffset, endOffset <= offer.size,
      endOffset - sentOffset <= UInt64(HomeFilesLimits.chunkSize),
      endOffset - ackedOffset <= windowBytes
    else { return false }
    sentOffset = endOffset
    return true
  }

  mutating func onAck(_ ack: HomeFilesAck, now: TimeInterval) -> Bool {
    guard phase == .sending, ack.id == offer.id, ack.received >= ackedOffset,
      ack.received <= sentOffset, ack.received <= offer.size
    else { return false }
    if ack.received > ackedOffset {
      ackedOffset = ack.received
      lastActivityAt = now
    }
    return true
  }

  mutating func onComplete(_ receipt: HomeFilesReceipt, now: TimeInterval) -> Bool {
    guard phase == .sending, receipt.id == offer.id, receipt.path != nil,
      sentOffset == offer.size
    else { return false }
    ackedOffset = offer.size
    lastActivityAt = now
    phase = .completed
    return true
  }

  mutating func onCancel(_ cancel: HomeFilesCancel) -> Bool {
    guard isActive, cancel.isValid, cancel.id == offer.id else { return false }
    phase = .cancelled(cancel.reason)
    return true
  }

  mutating func cancelLocally(reason: String) -> HomeFilesCancel? {
    guard isActive else { return nil }
    phase = .cancelled(reason)
    return HomeFilesCancel(id: offer.id, reason: reason)
  }

  func isTimedOut(
    now: TimeInterval, offerTimeout: TimeInterval = HomeFilesLimits.offerTimeout,
    idleTimeout: TimeInterval = HomeFilesLimits.transferIdleTimeout
  ) -> Bool {
    switch phase {
    case .offered: return now - startedAt >= offerTimeout
    case .sending: return now - lastActivityAt >= idleTimeout
    case .completed, .cancelled: return false
    }
  }
}

/// What one Mac refusal means for the run. Only `rateLimited` is retried.
enum HomeFilesRefusal {
  enum Effect: Equatable {
    case retryOffer
    case item(HomeFilesItemReason)
    case stop(HomeFilesStop)
  }

  static func decide(_ reason: String) -> Effect {
    switch reason {
    case "rateLimited": return .retryOffer
    case "busy": return .stop(.busy)
    case "noRoom": return .stop(.noRoom)
    case "cantSave", "storage": return .stop(.cantSave)
    case "locked": return .stop(.locked)
    case "background": return .stop(.background)
    case "unconsented": return .stop(.notAllowed)
    case "cancelled", "declined": return .stop(.stoppedOnMac)
    case "hashMismatch": return .item(.changed)
    case "invalid": return .item(.refused)
    case "failed": return .item(.refused)
    case "timeout", "disconnected": return .stop(.lost)
    default: return .item(.refused)
    }
  }
}

/// The list's meaning for one link, kept pure. Timers start on the first
/// unlocked list, reset on lock and on a new link, and a later grant always
/// wins over an earlier "not allowed" hint. A missing `filesOnly` answer after
/// the support deadline is an older Mac; a present answer without a grant is
/// simply not allowed yet (the Mac's own switch, or a grant not issued yet).
struct HomeFilesLinkWatch: Equatable {
  enum Change: Equatable {
    case waiting
    case locked
    case notAllowed
    case outdated
    case ready(UUID)
    case grantLost
    case grantChanged(UUID)
  }

  private(set) var grant: UUID?
  private var firstUnlockedAt: TimeInterval?
  private var sawAnswer = false

  mutating func observe(
    _ list: HomeFilesList, at now: TimeInterval,
    notAllowedHint: TimeInterval = HomeFilesLimits.notAllowedHint,
    supportDeadline: TimeInterval = HomeFilesLimits.supportDeadline
  ) -> Change {
    if list.isLocked {
      firstUnlockedAt = nil
      sawAnswer = false
      if grant != nil {
        grant = nil
        return .grantLost
      }
      return .locked
    }
    if firstUnlockedAt == nil { firstUnlockedAt = now }
    let waited = now - (firstUnlockedAt ?? now)
    guard list.answersFilesOnly else {
      return waited >= supportDeadline ? .outdated : .waiting
    }
    sawAnswer = true
    if let next = list.grant {
      let previous = grant
      grant = next
      if previous == nil { return .ready(next) }
      return previous == next ? .ready(next) : .grantChanged(next)
    }
    if grant != nil {
      grant = nil
      return .grantLost
    }
    return waited >= notAllowedHint ? .notAllowed : .waiting
  }

  /// Seconds until the next list-free answer could change, or nil when it is settled.
  func nextCheck(
    after now: TimeInterval, notAllowedHint: TimeInterval = HomeFilesLimits.notAllowedHint,
    supportDeadline: TimeInterval = HomeFilesLimits.supportDeadline
  ) -> TimeInterval? {
    guard let first = firstUnlockedAt else { return nil }
    let waited = now - first
    let limit = sawAnswer ? (grant == nil ? notAllowedHint : nil) : supportDeadline
    guard let limit else { return nil }
    return max(0, limit - waited)
  }

  /// A new link starts the timers over.
  mutating func reset() {
    grant = nil
    firstUnlockedAt = nil
    sawAnswer = false
  }
}

/// Name, token, digest and MIME rules shared with the Mac's `UploadWire` and
/// `UploadNames`, so an offer the phone sends is one the Mac can parse.
enum HomeFilesWire {
  static func isValidToken(_ value: String) -> Bool {
    guard value.count == HomeFilesLimits.tokenLength, value == value.lowercased(),
      let parsed = UUID(uuidString: value)
    else { return false }
    return parsed.uuidString.lowercased() == value
  }

  static func isValidSHA256(_ value: String) -> Bool {
    guard value.utf8.count == 64 else { return false }
    return value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }

  /// The Mac's `FileTransfer.isValidFileName` plus its upload-only rules.
  static func validName(_ value: String) -> Bool {
    guard !value.isEmpty, value.utf8.count <= HomeFilesLimits.maxNameBytes,
      value != ".", value != "..", !value.hasPrefix("."), !value.contains(":"),
      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return false }
    for scalar in value.unicodeScalars {
      if scalar == "/" || scalar == "\\" || scalar.value == 0 { return false }
      if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) {
        return false
      }
      if (0x2028...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) {
        return false
      }
      if (0x200B...0x200F).contains(scalar.value) || (0x2060...0x2064).contains(scalar.value)
        || scalar.value == 0xFEFF
      {
        return false
      }
      if scalar.properties.generalCategory == .format { return false }
    }
    return true
  }

  static func sanitizeMimeType(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty, trimmed.utf8.count <= 128 else { return nil }
    let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
    func isToken(_ part: Substring) -> Bool {
      part.unicodeScalars.allSatisfy { scalar in
        (0x30...0x39).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
          || scalar == "." || scalar == "-" || scalar == "+" || scalar == "_"
      }
    }
    return isToken(parts[0]) && isToken(parts[1]) ? trimmed : nil
  }

  /// `/`, `:` and NUL become `-`; other control, format and separator characters
  /// are removed; NFC; ends trimmed; no hidden name; cut to 255 bytes keeping a
  /// short extension. Idempotent, exactly as the Mac's `UploadNames.clean`.
  static func clean(_ name: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in name.unicodeScalars {
      if scalar.value == 0 || scalar == "/" || scalar == ":" || scalar == "\\" {
        scalars.append("-")
        continue
      }
      switch scalar.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator: continue
      default: scalars.append(scalar)
      }
    }
    var out = trimmed(String(scalars).precomposedStringWithCanonicalMapping)
    if out.utf8.first == UInt8(ascii: ".") { out = HomeFilesLimits.fallbackName + out }
    if out.isEmpty { out = HomeFilesLimits.fallbackName }
    out = cut(out)
    return out.isEmpty ? HomeFilesLimits.fallbackName : out
  }

  static func trimmed(_ value: String) -> String {
    var scalars = Array(value.unicodeScalars.drop(while: \.properties.isWhitespace))
    while let last = scalars.last, last.properties.isWhitespace || last == "." { scalars.removeLast() }
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    return String(view)
  }

  static func split(_ name: String) -> (base: String, ext: String?) {
    let scalars = Array(name.unicodeScalars)
    guard let dot = scalars.lastIndex(of: "."), dot > 0, dot < scalars.count - 1 else {
      return (name, nil)
    }
    var base = String.UnicodeScalarView(), ext = String.UnicodeScalarView()
    base.append(contentsOf: scalars[..<dot])
    ext.append(contentsOf: scalars[(dot + 1)...])
    let suffix = String(ext)
    guard suffix.utf8.count <= HomeFilesLimits.maxExtensionBytes else { return (name, nil) }
    return (String(base), suffix)
  }

  static func cut(_ name: String) -> String {
    guard name.utf8.count > HomeFilesLimits.maxNameBytes else { return name }
    let (base, ext) = split(name)
    let budget = ext.map { HomeFilesLimits.maxNameBytes - $0.utf8.count - 1 }
      ?? HomeFilesLimits.maxNameBytes
    var kept = "", used = 0
    for character in base {
      let count = String(character).utf8.count
      if used + count > budget { break }
      kept.append(character)
      used += count
    }
    if kept.isEmpty, ext != nil { kept = HomeFilesLimits.fallbackName }
    return trimmed(ext.map { kept + "." + $0 } ?? kept)
  }

  static func control<T: Encodable>(_ op: HomeFilesOutbound.Op, _ value: T) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let body = try? encoder.encode(value), !body.isEmpty,
      1 + body.count <= HomeFilesLimits.maxControlPayloadBytes
    else { return nil }
    return Data([op.rawValue]) + body
  }
}

extension Data {
  mutating func appendBigEndian(_ value: UInt64) {
    for index in stride(from: 56, through: 0, by: -8) {
      append(UInt8(truncatingIfNeeded: value >> UInt64(index)))
    }
  }

  func readBigEndian(_ type: UInt64.Type, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
      value = value << 8 | UInt64(self[startIndex + offset + index])
    }
    return value
  }
}
