import Foundation

/// The pure policy of one paste into the paired Terminal: admission, the
/// unbracketed line-break warning, grapheme-safe framing and the opened/closed
/// state an interruption leaves behind. Nothing here reads the clipboard, a
/// view or a socket, so `HomeTerminalPasteProbe` compiles it alone.
enum HomeTerminalPaste {
  /// The Mac's waiting-input buffer is 8 * MacTerminal.maxChunkBytes (32 KiB).
  /// A paste admitted under this bound cannot overflow it even if the PTY
  /// stops draining; anything already queued counts against it.
  static let maxBytes = 8 * HomeTerminalLimits.maxChunkBytes

  static let bracketedOpener = Data([0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E])
  static let bracketedCloser = Data([0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])

  /// Whether a paste may read the clipboard at all. A paste is user input: it
  /// needs the viewer, an opened session, the foreground, the exact live owner
  /// and no suspension. Every check is read again after any confirmation.
  static func allowsInput(
    viewerActive: Bool, ready: Bool, suspended: Bool, attached: Bool,
    appActive: Bool, ownerCurrent: Bool
  ) -> Bool {
    viewerActive && ready && !suspended && attached && appActive && ownerCurrent
  }

  /// The paste cap counts the encoded bytes and everything already queued.
  static func admits(encodedBytes: Int, pendingInputBytes: Int) -> Bool {
    guard encodedBytes > 0, pendingInputBytes >= 0 else { return false }
    return encodedBytes <= max(0, maxBytes - pendingInputBytes)
  }

  /// The clipboard text as the encoder should see it: a CRLF pair is one line
  /// break, so a Windows-style line runs (and counts) once, not twice.
  static func normalizedText(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\n")
  }

  /// Commands an unbracketed paste would run: the encoder writes every line
  /// break as one CR (Enter), so each CR executes the line before it. The tail
  /// after the last CR only reaches the line editor.
  static func commandsRun(in encoded: Data) -> Int {
    encoded.reduce(0) { $1 == 0x0D ? $0 + 1 : $0 }
  }

  /// A bracketed paste is inert until Enter, so only an unbracketed one asks
  /// first - and any line break is enough: one line plus a newline runs the
  /// moment the program's prompt returns, even though only one command runs.
  static func needsConfirmation(bracketed: Bool, encoded: Data) -> Bool {
    !bracketed && commandsRun(in: encoded) > 0
  }

  /// Whether the encoder framed this paste because the program asked for it.
  /// Read from the bytes so the answer can never disagree with what is sent.
  static func isBracketed(_ encoded: Data) -> Bool {
    encoded.count >= bracketedOpener.count + bracketedCloser.count
      && encoded.starts(with: bracketedOpener)
      && encoded.suffix(bracketedCloser.count) == bracketedCloser
  }

  /// Cuts one encoded paste into wire-sized frames, never inside a grapheme
  /// cluster: a dropped tail leaves whole characters. The bracketed opener
  /// stays in the first frame and the closer in the last. A grapheme larger
  /// than a frame falls back to its scalars, which are never split either.
  static func frames(
    _ encoded: Data, maxChunk: Int = HomeTerminalLimits.maxChunkBytes
  ) -> [Data] {
    guard maxChunk > 0, !encoded.isEmpty else { return [] }
    let opener = encoded.starts(with: bracketedOpener) ? bracketedOpener : Data()
    let closer =
      encoded.count >= opener.count + bracketedCloser.count
        && encoded.suffix(bracketedCloser.count) == bracketedCloser
      ? bracketedCloser : Data()
    let body = encoded.dropFirst(opener.count).dropLast(closer.count)
    let text = String(decoding: body, as: UTF8.self)

    var frames: [Data] = []
    var current = opener
    // The closer is reserved in every frame, so the last one always fits it.
    func append(_ unit: Data) {
      if current.count + unit.count + closer.count > maxChunk, !current.isEmpty {
        frames.append(current)
        current = Data()
      }
      current.append(unit)
    }
    for character in text {
      let unit = Data(String(character).utf8)
      if unit.count + closer.count <= maxChunk {
        append(unit)
      } else {
        for scalar in character.unicodeScalars { append(Data(String(scalar).utf8)) }
      }
    }
    current.append(closer)
    frames.append(current)
    return frames
  }

  /// The opened/closed state of a bracketed paste across interruptions. A
  /// suspension drops the rest of the user input; if the opener was already
  /// written and the closer was not, the caller queues the closer as a reply so
  /// the remote program leaves paste mode. Frames are FIFO, so at most one
  /// paste is ever open: the writer calls `began()` when an opener commits, and
  /// a paste queued behind another is not open yet.
  struct Tracker: Equatable {
    private var pending = false
    private var opened = false
    private var closed = true

    var isPending: Bool { pending }

    mutating func began() {
      pending = true
      opened = false
      closed = false
    }

    /// A frame was written; the first one is the opener and the last the closer.
    mutating func frameSent(closesPaste: Bool) {
      guard pending, !closed else { return }
      opened = true
      if closesPaste { finish() }
    }

    /// The closer a suspension must queue as a reply, or nil when no paste was
    /// left open. The dropped tail never comes back.
    mutating func closersForSuspension() -> Data? {
      defer { finish() }
      guard pending, opened, !closed else { return nil }
      return bracketedCloser
    }

    private mutating func finish() {
      pending = false
      opened = false
      closed = true
    }
  }
}
