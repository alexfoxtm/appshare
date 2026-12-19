import Foundation

/// The dedicated Terminal channel's wire subset: one strict kind 2 catalog, the
/// kind 23 Hello fields, kind 210 `MacTerminal.Frame` commands and the output
/// filter. Nothing here opens a socket or starts a shell, so the probe in
/// `tests/HomeTerminalWireProbe.swift` can compile this file alone.
enum HomeTerminalLimits {
  static let maxCatalogBytes = 64 * 1024
  static let maxChunkBytes = 4096
  static let frameHeaderBytes = 37
  static let maxFramePayloadBytes = frameHeaderBytes + maxChunkBytes
  static let minColumns = 2
  static let maxColumns = 360
  static let minRows = 2
  static let maxRows = 120
  static let maxPendingInputBytes = 64 * 1024
  /// The strict scanner descends only this far; a catalog is a handful of objects.
  static let maxJSONDepth = 32
}

/// FIFO for stalled Terminal input, kept pure so the offline probe can
/// exercise the exact ordering and byte accounting the socket relies on.
///
/// The session used to `removeFirst()` a plain array on every write: each pop
/// shifted every queued chunk, so draining many small entries behind a stalled
/// connection cost O(n^2) on the main actor under the same 64 KiB cap. This
/// keeps a head index instead and compacts the dead prefix only once it grows
/// past a threshold, giving amortized O(1) pops while preserving FIFO order
/// and exact byte counts. Each consumed slot is cleared on pop, so retained
/// memory tracks `bytes` even while the dead prefix waits for compaction.
struct HomeTerminalPendingInput {
  /// One queued write. A VT reply is terminal-generated protocol traffic, not
  /// user input: a suspension drops the latter but keeps the former.
  struct Entry: Equatable {
    /// Where this chunk sits in a bracketed paste. A suspension that drops the
    /// tail still sends the closer for a paste that was opened. The session
    /// marks at the wire, so a queued paste behind another one is never
    /// mistaken for open.
    enum PasteMark: Equatable {
      case none
      /// The paste's first frame: the write opens the program's paste mode.
      case opener
      case frame
      /// The paste's last frame: the closer leaves the program's paste mode.
      case closer
      /// The paste fits one frame: it opens and closes with the same write.
      case whole
    }

    let bytes: Data
    let isReply: Bool
    let paste: PasteMark

    init(bytes: Data, isReply: Bool = false, paste: PasteMark = .none) {
      self.bytes = bytes
      self.isReply = isReply
      self.paste = paste
    }
  }

  private var chunks: [Entry] = []
  private(set) var head = 0
  private(set) var bytes = 0

  /// Bytes still held by the backing storage, dead prefix included. The probe
  /// checks that consumed slots release their chunks instead of retaining them
  /// until compaction.
  var retainedBytes: Int {
    chunks.reduce(0) { $0 + $1.bytes.count }
  }

  /// The dead prefix compacts once it reaches this size and holds at least
  /// half the storage, so a full stall of tiny chunks drains in amortized O(1)
  /// per pop instead of shifting the array every time.
  static let compactionThreshold = 64

  var isEmpty: Bool { head >= chunks.count }
  var count: Int { chunks.count - head }
  var first: Entry? { head < chunks.count ? chunks[head] : nil }

  mutating func append(_ chunk: Data, isReply: Bool = false, paste: Entry.PasteMark = .none) {
    chunks.append(Entry(bytes: chunk, isReply: isReply, paste: paste))
    bytes += chunk.count
  }

  mutating func popFirst() -> Entry? {
    guard head < chunks.count else { return nil }
    let chunk = chunks[head]
    // Release the slot now: the head index alone would keep this chunk's
    // storage alive until the dead prefix is compacted.
    chunks[head] = Entry(bytes: Data())
    head += 1
    bytes -= chunk.bytes.count
    compactIfNeeded()
    return chunk
  }

  /// Drops queued user input for a suspension but keeps queued VT replies in
  /// order: they are protocol traffic for the same kept attachment, and the
  /// Mac's app may be waiting for them.
  mutating func removeUserInput() {
    guard head < chunks.count else { return }
    var kept: [Entry] = []
    kept.reserveCapacity(chunks.count - head)
    var keptBytes = 0
    for index in head..<chunks.count {
      let entry = chunks[index]
      guard entry.isReply else { continue }
      kept.append(entry)
      keptBytes += entry.bytes.count
    }
    chunks = kept
    head = 0
    bytes = keptBytes
  }

  mutating func removeAll() {
    chunks.removeAll(keepingCapacity: false)
    head = 0
    bytes = 0
  }

  private mutating func compactIfNeeded() {
    if head >= chunks.count {
      chunks.removeAll(keepingCapacity: false)
      head = 0
    } else if head >= Self.compactionThreshold, head * 2 >= chunks.count {
      chunks.removeFirst(head)
      head = 0
    }
  }
}

/// The PTY grid as the renderer and the session agree on it.
struct HomeTerminalGrid: Equatable {
  let cols: Int
  let rows: Int
}

/// What one grid update means for the queued kind 210 resize. Keeping this
/// pure lets the offline probe prove the A → B → A ordering the socket relies on.
enum HomeTerminalResize: Equatable {
  /// The committed grid is requested again with nothing in flight: drop a
  /// superseded unsent change instead of sending the wrong size last.
  case superseded
  /// The same change is already queued.
  case unchanged
  /// This grid must become the next pending write.
  case pending(HomeTerminalGrid)

  static func decide(
    committed: HomeTerminalGrid?, pending: HomeTerminalGrid?, inFlight: HomeTerminalGrid?,
    update: HomeTerminalGrid
  ) -> HomeTerminalResize {
    if let committed, committed == update, inFlight == nil { return .superseded }
    if pending == update { return .unchanged }
    return .pending(update)
  }
}

/// The writer's interleave bound, kept pure so the offline probe can prove
/// the exact scheduling the socket relies on. The iOS writer stages input
/// chunks in a FIFO and holds at most one latest-wins resize; serving input
/// strictly first lets sustained input (or VT replies re-fed as input)
/// starve a pending resize and leave the Mac on obsolete dimensions. After
/// this many consecutive input frames the writer serves one pending resize
/// before resuming input. Input chunks keep their FIFO order throughout;
/// only the resize slots between them.
enum HomeTerminalWriteInterleave {
  /// At most this many input frames precede one resize frame. It fits inside
  /// a full input FIFO (64 KiB / 4 KiB = 16 chunks), so even a stalled drain
  /// reaches the resize without waiting out the queue.
  static let maxInputsBeforeResize = 8

  /// Whether the writer serves the pending resize next. With no input queued
  /// the resize goes immediately; with input queued it goes once the bound
  /// is reached, so a continuously refilled FIFO still yields every bound frames.
  static func servesResize(hasInput: Bool, hasResize: Bool, inputsSinceResize: Int) -> Bool {
    guard hasResize else { return false }
    guard hasInput else { return true }
    return inputsSinceResize >= maxInputsBeforeResize
  }
}

/// User input belongs to one continuous foreground episode of one attachment.
/// Every active-state change is a new generation, so neither a queued chunk nor
/// a delayed toolbar call from before an interruption can authorize input after
/// the resume. Kept pure so the offline probe proves the exact transitions.
struct HomeTerminalInputFence {
  struct State: Equatable {
    let generation: UInt64
    let active: Bool
  }

  /// The JS contract starts its generation at one; zero is never accepted.
  static let initialGeneration: UInt64 = 1

  private var state = State(generation: initialGeneration, active: true)

  func snapshot() -> State { state }

  /// Starts or ends one input episode. Repeating the same state keeps it.
  @discardableResult
  mutating func setActive(_ active: Bool) -> State {
    if state.active != active {
      state = State(generation: state.generation + 1, active: active)
    }
    return state
  }

  /// The exact generation of the currently active episode.
  func allows(_ generation: UInt64) -> Bool {
    state.active && state.generation == generation
  }

  /// Legacy JS cannot prove it belongs to any resumed presentation: it may
  /// only use the initial generation, before the first interruption.
  func allowsToolbar(_ generation: UInt64?) -> Bool {
    allows(generation ?? Self.initialGeneration)
  }
}

/// The delivery policy of one link, kept pure so the offline probe can exercise
/// the exact decision the socket makes. A dedicated Terminal link delivers its
/// catalog, a goodbye and bounded kind 210 frames, and nothing else. A files
/// link delivers its catalog, upload replies and a goodbye, and drains the rest.
/// An ordinary Mirror link keeps its picture filtering.
enum HomeTerminalDelivery {
  static func admits(
    wireKind: Int, terminalMode: Bool, filesMode: Bool = false, pictureGranted: Bool
  ) -> Bool {
    if wireKind == 2 { return true } // window list / catalog
    if wireKind == 22 { return true } // goodbye
    // Window artwork: the session decides from the live choices list whether
    // it is usable, so an ordinary link reads it and drops it, never errors.
    if wireKind == 215 { return !terminalMode }
    if terminalMode { return wireKind == 210 }
    if filesMode { return wireKind == 209 }
    // The Mac's pointer shape (14) and its standard flag (50): display-only,
    // so they ride whatever the picture grant is doing.
    if wireKind == 14 || wireKind == 50 { return true }
    if wireKind == 207 || wireKind == 16 || wireKind == 43 { return true }
    // The Mac's text focus is the ordinary Mirror link's; the two dedicated
    // links returned above.
    if wireKind == 225 { return true }
    // A shared window's wait is a reason, not a picture: the Mac sends it
    // exactly while the capture is suspended, so it needs no picture grant.
    if wireKind == 226 { return true }
    if pictureGranted && (wireKind == 0 || wireKind == 1) { return true }
    // The ordinary mirror link drains a kind it does not use (Android already
    // does): a newer host may send a message this build has no case for, and
    // closing the link would lose the share. Media without a grant, and the
    // dedicated Terminal and Files links' own traffic, stay refused.
    return wireKind != 0 && wireKind != 1 && wireKind != 209 && wireKind != 210
  }
}

/// Kind 23 for the dedicated link: the ordinary four values, viewerModes 1 and
/// terminalConsent 1. It never carries singleWindow, macTerminal or any other grant.
struct HomeTerminalHello: Encodable, Equatable {
  var appVersion: String?
  var build: String?
  var protocolVersion: Int = 1
  var device: String?
  let viewerModes = 1
  let terminalConsent = 1

  enum CodingKeys: String, CodingKey {
    case appVersion, build, device, viewerModes, terminalConsent
    case protocolVersion = "protocol"
  }
}

/// One strict JSON scanner used before decoding a Terminal catalog. It rejects
/// nulls, duplicate object keys, fractional or exponent numbers and trailing
/// bytes, so a decoder can never coerce an empty object or a repeated field
/// into a grant.
enum HomeTerminalJSON {
  static func isStrict(_ data: Data, maxBytes: Int = HomeTerminalLimits.maxCatalogBytes) -> Bool {
    guard data.count <= maxBytes else { return false }
    var scanner = Scanner(bytes: [UInt8](data))
    return scanner.scanValue(depth: 0) && scanner.scanEnd()
  }

  private struct Scanner {
    let bytes: [UInt8]
    var index = 0

    private var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func scanEnd() -> Bool {
      skipWhitespace()
      return index == bytes.count
    }

    mutating func scanValue(depth: Int) -> Bool {
      guard depth <= HomeTerminalLimits.maxJSONDepth else { return false }
      skipWhitespace()
      guard let byte = peek else { return false }
      switch byte {
      case 0x7B: return scanObject(depth: depth)
      case 0x5B: return scanArray(depth: depth)
      case 0x22: return scanString() != nil
      case 0x74: return scanLiteral("true")
      case 0x66: return scanLiteral("false")
      default: return scanNumber()
      }
    }

    private mutating func skipWhitespace() {
      while let byte = peek, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
        index += 1
      }
    }

    private mutating func scanObject(depth: Int) -> Bool {
      index += 1
      skipWhitespace()
      var keys = Set<String>()
      if peek == 0x7D {
        index += 1
        return true
      }
      while true {
        skipWhitespace()
        guard let key = scanString(), keys.insert(key).inserted else { return false }
        skipWhitespace()
        guard peek == 0x3A else { return false }
        index += 1
        guard scanValue(depth: depth + 1) else { return false }
        skipWhitespace()
        if peek == 0x7D {
          index += 1
          return true
        }
        guard peek == 0x2C else { return false }
        index += 1
      }
    }

    private mutating func scanArray(depth: Int) -> Bool {
      index += 1
      skipWhitespace()
      if peek == 0x5D {
        index += 1
        return true
      }
      while true {
        guard scanValue(depth: depth + 1) else { return false }
        skipWhitespace()
        if peek == 0x5D {
          index += 1
          return true
        }
        guard peek == 0x2C else { return false }
        index += 1
      }
    }

    private mutating func scanLiteral(_ text: String) -> Bool {
      let literal = Array(text.utf8)
      guard index + literal.count <= bytes.count,
        bytes[index..<(index + literal.count)].elementsEqual(literal)
      else { return false }
      index += literal.count
      return true
    }

    private mutating func scanNumber() -> Bool {
      if peek == 0x2D { index += 1 }
      guard let first = peek, first >= 0x30, first <= 0x39 else { return false }
      if first == 0x30 {
        index += 1
      } else {
        while let byte = peek, byte >= 0x30, byte <= 0x39 { index += 1 }
      }
      // Terminal catalogs carry only integers; a fraction or exponent is a coercion.
      guard peek != 0x2E, peek != 0x65, peek != 0x45 else { return false }
      return true
    }

    private mutating func scanString() -> String? {
      guard peek == 0x22 else { return nil }
      index += 1
      var scalars: [UInt8] = []
      while index < bytes.count {
        let byte = bytes[index]
        index += 1
        switch byte {
        case 0x22:
          return String(bytes: scalars, encoding: .utf8)
        case 0x00...0x1F:
          return nil
        case 0x5C:
          guard index < bytes.count else { return nil }
          let escape = bytes[index]
          index += 1
          switch escape {
          case 0x22, 0x5C, 0x2F: scalars.append(escape)
          case 0x62: scalars.append(0x08)
          case 0x66: scalars.append(0x0C)
          case 0x6E: scalars.append(0x0A)
          case 0x72: scalars.append(0x0D)
          case 0x74: scalars.append(0x09)
          case 0x75:
            guard let code = scanHex4() else { return nil }
            if (0xD800...0xDBFF).contains(code) {
              guard index + 1 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                return nil
              }
              index += 2
              guard let low = scanHex4(), (0xDC00...0xDFFF).contains(low) else { return nil }
              let value = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
              guard let scalar = Unicode.Scalar(value) else { return nil }
              scalars.append(contentsOf: String(Character(scalar)).utf8)
            } else {
              guard !(0xDC00...0xDFFF).contains(code), let scalar = Unicode.Scalar(code) else {
                return nil
              }
              scalars.append(contentsOf: String(Character(scalar)).utf8)
            }
          default:
            return nil
          }
        default:
          scalars.append(byte)
        }
      }
      return nil
    }

    private mutating func scanHex4() -> UInt32? {
      guard index + 4 <= bytes.count else { return nil }
      var value: UInt32 = 0
      for _ in 0..<4 {
        let byte = bytes[index]
        index += 1
        let digit: UInt32
        switch byte {
        case 0x30...0x39: digit = UInt32(byte - 0x30)
        case 0x41...0x46: digit = UInt32(byte - 0x41 + 10)
        case 0x61...0x66: digit = UInt32(byte - 0x61 + 10)
        default: return nil
        }
        value = value << 4 | digit
      }
      return value
    }
  }
}

/// The terminal kind 2: the Mac's identity and one consent generation.
/// `active` at the top level stays `{"none":{}}`; the mode's own `active` is
/// only "terminal" on a grant. A pending or granted catalog repeats the
/// launchID and the request UUID it consumed.
struct HomeTerminalCatalog: Decodable, Equatable {
  enum Consent: Equatable {
    case offered
    case pending(request: String)
    case granted(request: String, attachment: String)
  }

  let macName: String
  /// Required and canonical: the same host launch on every catalog of one
  /// consent flow, and never one of the L/G/N/A/U roles.
  let launchID: String
  let generation: String
  let consent: Consent

  static let maxNameBytes = 256

  private struct Field: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }

  static func parse(_ data: Data) -> HomeTerminalCatalog? {
    guard HomeTerminalJSON.isStrict(data) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }

  /// A pre-Hello waiting list: the idle catalog with no viewer modes and no
  /// grants. Only this is ignored while waiting; any other unreadable list is not.
  /// It carries exactly the inert fields the AppShare Mac publishes at connect
  /// (`StreamCoordinator.scopedList`), and every one of them is checked: no
  /// inventory, input capability or grant may pass as waiting metadata.
  static func isWaitingList(_ data: Data) -> Bool {
    guard HomeTerminalJSON.isStrict(data) else { return false }
    return (try? JSONDecoder().decode(WaitingList.self, from: data)) != nil
  }

  private struct WaitingList: Decodable {
    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Field.self)
      let keys = Set(fields.allKeys.map(\.stringValue))
      let allowed: Set<String> = [
        "macName", "protocol", "scopedWindow", "launchID", "active", "windows", "locked",
        "offConsole", "hostVersion", "pointerTilt", "scopedViewport",
      ]
      guard keys.isSubset(of: allowed),
        keys.contains("macName"), keys.contains("scopedWindow"), keys.contains("active"),
        keys.contains("windows"),
        try fields.decode(Bool.self, forKey: Field("scopedWindow")),
        try fields.decode([String: [String: String]].self, forKey: Field("active")) == ["none": [:]],
        try fields.decode([String].self, forKey: Field("windows")).isEmpty
      else { throw Self.invalid() }
      _ = try fields.decode(String.self, forKey: Field("macName"))
      if keys.contains("protocol") {
        guard try fields.decode(Int.self, forKey: Field("protocol")) == 1 else { throw Self.invalid() }
      }
      if keys.contains("launchID") {
        // The pre-Hello general list carries the host's launch ID in UUID's
        // native uppercase; it is inert here. The terminal offer itself below
        // requires the canonical lowercase form.
        guard HomeTerminalCatalog.isAnyCaseNonzeroUUID(
          try fields.decode(String.self, forKey: Field("launchID")))
        else {
          throw Self.invalid()
        }
      }
      if keys.contains("hostVersion") {
        guard try fields.decode(String.self, forKey: Field("hostVersion")).utf8.count <= 256 else {
          throw Self.invalid()
        }
      }
      for key in ["locked", "offConsole"] where keys.contains(key) {
        guard try fields.decode(Bool.self, forKey: Field(key)) == false else { throw Self.invalid() }
      }
      // Both are inert advertisements on the 329/330 host's idle list.
      if keys.contains("pointerTilt") {
        guard try fields.decode(Int.self, forKey: Field("pointerTilt")) == 1 else { throw Self.invalid() }
      }
      if keys.contains("scopedViewport") {
        guard try fields.decode(Int.self, forKey: Field("scopedViewport")) == 1 else { throw Self.invalid() }
      }
    }

    private static func invalid() -> DecodingError {
      DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid waiting list"))
    }
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Field.self)
    let keys = Set(fields.allKeys.map(\.stringValue))
    let base: Set<String> = ["macName", "protocol", "scopedWindow", "active", "windows", "viewerModes"]
    // The Mac's consent correlation needs the launch ID on every catalog.
    guard keys == base.union(["launchID"]) else { throw Self.invalid() }

    macName = try fields.decode(String.self, forKey: Field("macName"))
    guard macName.utf8.count <= Self.maxNameBytes else { throw Self.invalid() }
    guard try fields.decode(Int.self, forKey: Field("protocol")) == 1 else { throw Self.invalid() }
    guard try fields.decode(Bool.self, forKey: Field("scopedWindow")) else { throw Self.invalid() }
    launchID = try fields.decode(String.self, forKey: Field("launchID"))
    guard Self.isNonzeroUUID(launchID) else { throw Self.invalid() }
    guard try fields.decode([String: [String: String]].self, forKey: Field("active")) == ["none": [:]],
      try fields.decode([String].self, forKey: Field("windows")).isEmpty
    else { throw Self.invalid() }

    let modes = try fields.nestedContainer(keyedBy: Field.self, forKey: Field("viewerModes"))
    let modeKeys = Set(modes.allKeys.map(\.stringValue))
    generation = try modes.decode(String.self, forKey: Field("generation"))
    guard Self.isNonzeroUUID(generation), generation != launchID,
      try modes.decode([String].self, forKey: Field("offered")) == ["terminal"]
    else { throw Self.invalid() }

    let consentFields = try modes.nestedContainer(keyedBy: Field.self, forKey: Field("terminalConsent"))
    let consentKeys = Set(consentFields.allKeys.map(\.stringValue))
    guard try consentFields.decode(Int.self, forKey: Field("version")) == 1 else { throw Self.invalid() }
    switch try consentFields.decode(String.self, forKey: Field("phase")) {
    case "offered":
      guard modeKeys == ["generation", "offered", "terminalConsent"],
        consentKeys == ["version", "phase"]
      else { throw Self.invalid() }
      consent = .offered
    case "pending":
      guard modeKeys == ["generation", "offered", "terminalConsent"],
        consentKeys == ["version", "phase", "request"]
      else { throw Self.invalid() }
      let request = try consentFields.decode(String.self, forKey: Field("request"))
      guard Self.isNonzeroUUID(request), request != generation, request != launchID else {
        throw Self.invalid()
      }
      consent = .pending(request: request)
    case "granted":
      guard modeKeys == ["generation", "offered", "active", "terminalConsent"],
        consentKeys == ["version", "phase", "request", "attachment"],
        try modes.decode(String.self, forKey: Field("active")) == "terminal"
      else { throw Self.invalid() }
      let request = try consentFields.decode(String.self, forKey: Field("request"))
      let attachment = try consentFields.decode(String.self, forKey: Field("attachment"))
      guard Self.isNonzeroUUID(request), Self.isNonzeroUUID(attachment),
        request != generation, request != launchID, attachment != generation,
        attachment != request, attachment != launchID
      else { throw Self.invalid() }
      consent = .granted(request: request, attachment: attachment)
    default:
      throw Self.invalid()
    }
  }

  static func isLowercaseUUID(_ token: String) -> Bool {
    guard token.count == 36, token == token.lowercased(), let parsed = UUID(uuidString: token) else {
      return false
    }
    return parsed.uuidString.lowercased() == token
  }

  static func isNonzeroUUID(_ token: String) -> Bool {
    isLowercaseUUID(token) && token != "00000000-0000-0000-0000-000000000000"
  }

  /// Waiting-list identity only: the host writes UUID's native uppercase there.
  static func isAnyCaseNonzeroUUID(_ token: String) -> Bool {
    guard token.count == 36, let parsed = UUID(uuidString: token) else { return false }
    return parsed.uuidString.lowercased() != "00000000-0000-0000-0000-000000000000"
  }

  private static func invalid() -> DecodingError {
    DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid terminal catalog"))
  }
}

/// Kind 216, exactly as the Terminal path sends it: the current offer's
/// generation, mode terminal and the integer marker. No display, control,
/// singleWindow or user-supplied identifier.
struct HomeTerminalModeRequest: Encodable, Equatable {
  var generation: String
  var mode = "terminal"
  var terminalConsent = 1
}

/// The kind 210 subset: open, opened, input, output, resize, close and ended.
/// Start, reattach and detach are not part of this non-resumable channel.
struct HomeTerminalFrame: Equatable {
  enum Direction { case viewer, host }

  enum EndReason: UInt8, Equatable {
    case exited, unavailable, busy, failed, locked, disconnected, paused, missing
  }

  enum Command: Equatable {
    case open(columns: Int, rows: Int)
    case opened
    case input(Data)
    case output(Data)
    case resize(columns: Int, rows: Int)
    case close
    case ended(EndReason)
  }

  let id: UUID
  let command: Command

  static func validSize(columns: Int, rows: Int) -> Bool {
    (HomeTerminalLimits.minColumns...HomeTerminalLimits.maxColumns).contains(columns)
      && (HomeTerminalLimits.minRows...HomeTerminalLimits.maxRows).contains(rows)
  }

  func encoded() -> Data? {
    let operation: UInt8
    var body = Data()
    switch command {
    case let .open(columns, rows):
      guard Self.validSize(columns: columns, rows: rows) else { return nil }
      operation = 1
      body = Self.size(columns: columns, rows: rows)
    case .opened:
      operation = 2
    case let .input(bytes):
      guard Self.validChunk(bytes) else { return nil }
      operation = 3
      body = bytes
    case let .output(bytes):
      guard Self.validChunk(bytes) else { return nil }
      operation = 4
      body = bytes
    case let .resize(columns, rows):
      guard Self.validSize(columns: columns, rows: rows) else { return nil }
      operation = 5
      body = Self.size(columns: columns, rows: rows)
    case .close:
      operation = 6
    case let .ended(reason):
      operation = 7
      body = Data([reason.rawValue])
    }
    var wire = Data([operation])
    wire.append(contentsOf: id.uuidString.lowercased().utf8)
    wire.append(body)
    return wire
  }

  static func decode(_ data: Data, from direction: Direction) -> HomeTerminalFrame? {
    guard (HomeTerminalLimits.frameHeaderBytes...HomeTerminalLimits.maxFramePayloadBytes).contains(data.count),
      let operation = data.first
    else { return nil }
    let token = String(decoding: data.dropFirst().prefix(HomeTerminalLimits.frameHeaderBytes - 1), as: UTF8.self)
    guard let id = UUID(uuidString: token), id.uuidString.lowercased() == token else { return nil }
    let body = Data(data.dropFirst(HomeTerminalLimits.frameHeaderBytes))
    let command: Command
    switch (direction, operation) {
    case (.viewer, 1), (.viewer, 5):
      guard body.count == 4 else { return nil }
      let dimensions = [UInt8](body)
      let columns = Int(dimensions[0]) * 256 + Int(dimensions[1])
      let rows = Int(dimensions[2]) * 256 + Int(dimensions[3])
      guard validSize(columns: columns, rows: rows) else { return nil }
      command = operation == 1 ? .open(columns: columns, rows: rows) : .resize(columns: columns, rows: rows)
    case (.host, 2) where body.isEmpty:
      command = .opened
    case (.viewer, 3), (.host, 4):
      guard validChunk(body) else { return nil }
      command = operation == 3 ? .input(body) : .output(body)
    case (.viewer, 6) where body.isEmpty:
      command = .close
    case (.host, 7):
      guard body.count == 1, let byte = body.first, let reason = EndReason(rawValue: byte) else {
        return nil
      }
      command = .ended(reason)
    default:
      return nil
    }
    return HomeTerminalFrame(id: id, command: command)
  }

  private static func size(columns: Int, rows: Int) -> Data {
    Data([UInt8(columns >> 8), UInt8(columns & 255), UInt8(rows >> 8), UInt8(rows & 255)])
  }

  private static func validChunk(_ bytes: Data) -> Bool {
    (1...HomeTerminalLimits.maxChunkBytes).contains(bytes.count)
  }
}

/// The Mac's output filter, kept for the mobile reader: ordinary VT and UTF-8
/// pass; control strings that can load images, request local files or change
/// the clipboard are discarded whole, across network frames.
struct HomeTerminalOutputFilter {
  private enum Mode { case text, escape, charset, csi, skipCSI, controlString, stringEscape }

  static let maxSequenceBytes = 68

  private var mode: Mode = .text
  private var utf8: [UInt8] = []
  private var utf8Length = 0
  private var escapeBytes: [UInt8] = []

  mutating func filter(_ bytes: Data) -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    for byte in bytes {
      if !utf8.isEmpty {
        if validContinuation(byte) {
          utf8.append(byte)
          if utf8.count == utf8Length {
            let scalar = utf8
            utf8.removeAll(keepingCapacity: true)
            if scalar[0] == 0xC2, (0x80...0x9F).contains(scalar[1]) {
              appendControl(scalar[1], to: &output)
            } else {
              appendScalar(scalar, to: &output)
            }
          }
          continue
        }
        utf8.removeAll(keepingCapacity: true)
      }
      switch byte {
      case 0xC2...0xDF: utf8Length = 2
      case 0xE0...0xEF: utf8Length = 3
      case 0xF0...0xF4: utf8Length = 4
      case 0...0x9F:
        appendControl(byte, to: &output)
        continue
      default:
        continue
      }
      utf8.append(byte)
    }
    return output
  }

  private func validContinuation(_ byte: UInt8) -> Bool {
    guard (0x80...0xBF).contains(byte) else { return false }
    if utf8.count != 1 { return true }
    switch utf8[0] {
    case 0xE0: return byte >= 0xA0
    case 0xED: return byte <= 0x9F
    case 0xF0: return byte >= 0x90
    case 0xF4: return byte <= 0x8F
    default: return true
    }
  }

  private mutating func appendScalar(_ bytes: [UInt8], to output: inout [UInt8]) {
    switch mode {
    case .controlString, .stringEscape:
      mode = .controlString
    default:
      mode = .text
      escapeBytes.removeAll(keepingCapacity: true)
      output.append(contentsOf: bytes)
    }
  }

  private mutating func appendControl(_ byte: UInt8, to output: inout [UInt8]) {
    if mode == .controlString || mode == .stringEscape {
      if byte == 0x9C || byte == 0x07 || byte == 0x18 || byte == 0x1A
        || (mode == .stringEscape && byte == 0x5C)
      {
        mode = .text
      } else {
        mode = byte == 0x1B ? .stringEscape : .controlString
      }
      return
    }
    if byte == 0x1B {
      mode = .escape
      escapeBytes.removeAll(keepingCapacity: true)
      return
    }
    if [0x90, 0x98, 0x9D, 0x9E, 0x9F].contains(byte) {
      mode = .controlString
      escapeBytes.removeAll(keepingCapacity: true)
      return
    }
    if byte < 0x20 {
      // Ordinary C0 controls execute outside a pending sequence, so the
      // renderer never receives a partial ESC that disagrees with our state.
      if byte == 0x18 || byte == 0x1A {
        mode = .text
        escapeBytes.removeAll(keepingCapacity: true)
      }
      output.append(byte)
      return
    }
    if byte >= 0x7F { return }
    switch mode {
    case .text:
      output.append(byte)
    case .escape:
      switch byte {
      case 0x50, 0x58, 0x5D, 0x5E, 0x5F:
        mode = .controlString
      case 0x5B:
        mode = .csi
      case 0x28...0x2B, 0x23:
        escapeBytes = [byte]
        mode = .charset
      case 0x37, 0x38, 0x3D, 0x3E, 0x44, 0x45, 0x48, 0x4D, 0x63:
        output.append(contentsOf: [0x1B, byte])
        mode = .text
      default:
        mode = .text
      }
    case .charset:
      if (0x30...0x7E).contains(byte), let introducer = escapeBytes.first {
        output.append(contentsOf: [0x1B, introducer, byte])
      }
      escapeBytes.removeAll(keepingCapacity: true)
      mode = .text
    case .csi, .skipCSI:
      if (0x40...0x7E).contains(byte) {
        if mode == .csi {
          output.append(contentsOf: [0x1B, 0x5B])
          output.append(contentsOf: escapeBytes)
          output.append(byte)
        }
        escapeBytes.removeAll(keepingCapacity: true)
        mode = .text
      } else if mode == .csi {
        if escapeBytes.count < Self.maxSequenceBytes - 3 {
          escapeBytes.append(byte)
        } else {
          mode = .skipCSI
        }
      }
    case .controlString, .stringEscape:
      break
    }
  }
}
