import Foundation

// Offline probe for the paired Terminal's paste policy (no view, socket,
// clipboard or device):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/ios/HomeTerminalPaste.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalPasteProbe.swift \
//     -o /tmp/HomeTerminalPasteProbe && /tmp/HomeTerminalPasteProbe
//
// It pins the two rules the paste must never break (privacy and size) plus
// the framing and interrupted-paste state, and audits the wiring that the
// UIKit view and the socket cannot prove offline.

@main
private struct HomeTerminalPasteProbe {
  static func main() {
    admission()
    gate()
    confirmation()
    bracketing()
    framing()
    tracker()
    privacy()
    pasteLifecycle()
    print(
      "PASS home terminal paste: 32 KiB admission, cover/owner gate, grapheme framing, interrupted-paste closer, clipboard stays native"
    )
  }

  /// The whole paste fits the Mac's waiting-input buffer, counted with the queue.
  private static func admission() {
    expect(HomeTerminalPaste.maxBytes == 32 * 1024)
    expect(HomeTerminalPaste.admits(encodedBytes: 32 * 1024, pendingInputBytes: 0))
    expect(!HomeTerminalPaste.admits(encodedBytes: 32 * 1024 + 1, pendingInputBytes: 0))
    expect(HomeTerminalPaste.admits(encodedBytes: 1024, pendingInputBytes: 32 * 1024 - 1024))
    expect(!HomeTerminalPaste.admits(encodedBytes: 1025, pendingInputBytes: 32 * 1024 - 1024))
    expect(!HomeTerminalPaste.admits(encodedBytes: 1, pendingInputBytes: 32 * 1024))
    expect(!HomeTerminalPaste.admits(encodedBytes: 1, pendingInputBytes: 40 * 1024))
    expect(!HomeTerminalPaste.admits(encodedBytes: 0, pendingInputBytes: 0))
  }

  /// Nothing is pasted after a cover, a suspension, a detach, a background or a
  /// new owner: each condition alone refuses.
  private static func gate() {
    func allows(
      _ viewerActive: Bool = true, _ ready: Bool = true, _ suspended: Bool = false,
      _ attached: Bool = true, _ appActive: Bool = true, _ ownerCurrent: Bool = true
    ) -> Bool {
      HomeTerminalPaste.allowsInput(
        viewerActive: viewerActive, ready: ready, suspended: suspended, attached: attached,
        appActive: appActive, ownerCurrent: ownerCurrent)
    }
    expect(allows())
    expect(!allows(false), "a covering route")
    expect(!allows(true, false), "an unopened session")
    expect(!allows(true, true, true), "a suspension's privacy cover")
    expect(!allows(true, true, false, false), "a detached or reconnecting link")
    expect(!allows(true, true, false, true, false), "the background")
    expect(!allows(true, true, false, true, true, false), "a replaced owner")
  }

  /// Only an unbracketed paste asks first - and any line break is enough.
  private static func confirmation() {
    expect(HomeTerminalPaste.commandsRun(in: Data("ls\r".utf8)) == 1)
    expect(HomeTerminalPaste.commandsRun(in: Data("ls\rpwd\r".utf8)) == 2)
    expect(HomeTerminalPaste.commandsRun(in: Data("ls\rpwd".utf8)) == 1)
    expect(!HomeTerminalPaste.needsConfirmation(bracketed: false, encoded: Data("ls".utf8)))
    // One line plus a newline runs when the prompt returns: it asks too.
    expect(HomeTerminalPaste.needsConfirmation(bracketed: false, encoded: Data("ls\r".utf8)))
    expect(HomeTerminalPaste.needsConfirmation(bracketed: false, encoded: Data("ls\rpwd\r".utf8)))
    expect(!HomeTerminalPaste.needsConfirmation(bracketed: true, encoded: Data("ls\rpwd\r".utf8)))
    // A Windows-style line is one line break by the time it is encoded.
    expect(HomeTerminalPaste.normalizedText("ls\r\npwd\r") == "ls\npwd\r")
  }

  /// The encoder's framing is read back from its own bytes, never a second mode read.
  private static func bracketing() {
    var encoded = HomeTerminalPaste.bracketedOpener
    encoded.append(Data("ls\r".utf8))
    encoded.append(HomeTerminalPaste.bracketedCloser)
    expect(HomeTerminalPaste.isBracketed(encoded))
    expect(!HomeTerminalPaste.isBracketed(Data("ls\r".utf8)))
    expect(!HomeTerminalPaste.isBracketed(HomeTerminalPaste.bracketedOpener))
  }

  /// Frames stay within the wire chunk, whole characters, opener first, closer last.
  private static func framing() {
    let plain = Data("hello".utf8)
    expect(HomeTerminalPaste.frames(plain) == [plain])
    var bracketed = HomeTerminalPaste.bracketedOpener
    bracketed.append(Data("hello".utf8))
    bracketed.append(HomeTerminalPaste.bracketedCloser)
    expect(HomeTerminalPaste.frames(bracketed) == [bracketed])
    expect(HomeTerminalPaste.frames(Data()).isEmpty)

    var text = ""
    for _ in 0..<2000 { text += "👍🏽" }
    var long = HomeTerminalPaste.bracketedOpener
    long.append(Data(text.utf8))
    long.append(HomeTerminalPaste.bracketedCloser)
    let frames = HomeTerminalPaste.frames(long)
    expect(frames.count > 1)
    expect(frames.reduce(into: Data()) { $0.append($1) } == long)
    expect(frames.allSatisfy { !$0.isEmpty && $0.count <= 4096 })
    expect(frames.first?.starts(with: HomeTerminalPaste.bracketedOpener) == true)
    expect(frames.last?.suffix(HomeTerminalPaste.bracketedCloser.count) == HomeTerminalPaste.bracketedCloser)

    // Every cut is on a whole character: the frame bodies continue the text.
    var remaining = text
    for (index, frame) in frames.enumerated() {
      var body = frame.dropFirst(index == 0 ? HomeTerminalPaste.bracketedOpener.count : 0)
      if index == frames.count - 1 { body = body.dropLast(HomeTerminalPaste.bracketedCloser.count) }
      let piece = String(decoding: body, as: UTF8.self)
      expect(remaining.hasPrefix(piece), "a frame split a grapheme")
      remaining.removeFirst(piece.count)
    }
    expect(remaining.isEmpty)

    // One grapheme larger than a frame falls back to its scalars, never a cut scalar.
    var huge = "a"
    for _ in 0..<5000 { huge += "\u{0301}" }
    expect(huge.count == 1)
    let split = HomeTerminalPaste.frames(Data(huge.utf8), maxChunk: 64)
    expect(split.count > 1)
    expect(split.allSatisfy { !$0.isEmpty && $0.count <= 64 })
    expect(split.reduce(into: Data()) { $0.append($1) } == Data(huge.utf8))
  }

  /// A cut bracketed paste is closed; a paste that never opened is not.
  private static func tracker() {
    var tracker = HomeTerminalPaste.Tracker()
    tracker.began()
    expect(tracker.closersForSuspension() == nil, "a paste that never opened needs no closer")

    tracker.began()
    tracker.frameSent(closesPaste: false)
    expect(tracker.closersForSuspension() == HomeTerminalPaste.bracketedCloser)
    expect(tracker.closersForSuspension() == nil, "the closer is sent once")

    tracker.began()
    tracker.frameSent(closesPaste: true)
    expect(tracker.closersForSuspension() == nil, "a completed paste is closed")
  }

  /// The clipboard text stays in the native view: read once on the tap, encoded,
  /// never a property, a log or a JS payload.
  private static func privacy() {
    let view = source("ios/HomeTerminalView.swift")
    expect(
      view.components(separatedBy: "UIPasteboard.general").count - 1 == 2,
      "the clipboard is read in exactly one place")
    let paste = memberBody(view, "private func pasteFromClipboard()")
    expect(paste.contains("UIPasteboard.general.hasStrings"), "hasStrings first: no prompt when empty")
    expect(paste.contains("UIPasteboard.general.string"))
    for banned in ["onStatus", "print(", "NSLog", "UserDefaults", "FileManager"] {
      expect(!paste.contains(banned), "clipboard text must not reach \(banned)")
    }
    expect(paste.contains("HomeTerminalPaste.normalizedText(text)"), "CRLF counts once")
    expect(paste.contains("HomeTerminalPaste.isBracketed(encoded)"), "framing from the bytes")
    expect(
      !paste.contains("nativeBracketedPasteEnabled"),
      "mode 2004 is read once, inside the encoder")
    expect(paste.contains("confirmation.hold(readToken)"), "the prompt's loss is held as ours")

    expect(paste.contains("HomeTerminalPaste.allowsInput("))
    for label in ["viewerActive:", "ready:", "suspended:", "attached:", "appActive:", "ownerCurrent:"] {
      expect(paste.contains(label), "the paste gate must read \(label)")
    }
    expect(paste.contains("clearArmedModifier()"), "a paste never applies an armed modifier")

    let session = source("ios/HomeTerminalSession.swift")
    let send = memberBody(session, "func sendPaste(")
    expect(send.contains("HomeTerminalPaste.admits("))
    expect(!send.contains("end(.failed)"), "an oversized paste is refused whole, never fatal")
    expect(send.contains("mark = .opener"), "the first frame opens the paste")
    expect(send.contains("mark = .whole"), "a one-frame paste opens and closes at once")
    expect(!send.contains("pasteTracker.began()"), "the tracker follows the wire, not the enqueue")
    let suspend = memberBody(session, "func suspendInput()")
    expect(suspend.contains("pasteTracker.closersForSuspension()"))
    expect(suspend.contains("isReply: true"), "the closer is protocol traffic under the cover")
    let drain = memberBody(session, "private func drainWrites() async")
    expect(drain.contains("self.pasteTracker.began()"), "the opener commit begins the tracker")
    expect(drain.contains("self.pasteTracker.frameSent(closesPaste: true)"))
    expect(drain.contains("requiresForeground: !isReply"), "a paste is user input, not a reply")
  }

  /// A prompt-interrupted paste is one-shot: the owned return finishes it, and
  /// a real loss, a covered viewer or an end drops it.
  private static func pasteLifecycle() {
    let view = source("ios/HomeTerminalView.swift")
    let gain = memberBody(view, "private func gainForeground()")
    expect(gain.contains("deliverPendingPaste()"), "the owned return is the one delivery point")
    expect(
      memberBody(view, "private func loseForeground(").contains("pendingPaste = nil"),
      "a real loss drops it")
    expect(
      memberBody(view, "private func applyViewerActive()").contains("pendingPaste = nil"),
      "a covered viewer drops it")
    expect(
      memberBody(view, "private func end(").contains("pendingPaste = nil"),
      "an ended session drops it")
    expect(
      memberBody(view, "private func deliverPendingPaste()").contains("pendingPaste = nil"),
      "the one attempt forgets it first")
    expect(
      memberBody(view, "private func deliverPendingPaste()").contains("releasePasteRead()"),
      "the prompt's hold ends with the attempt")
    // The soft keyboard's armed Cmd+V pastes, exactly as on Android.
    let sendText = memberBody(view, "private func sendUserText(")
    expect(sendText.contains("pasteFromClipboard()"), "armed Cmd then v pastes on the keyboard")
  }

  private static func expect(_ condition: Bool, _ message: String = "") {
    precondition(condition, message)
  }

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // tests
      .deletingLastPathComponent()  // appshare-mirror
  }

  private static func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The text from `signature` to the next member declaration.
  private static func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next =
      [
        "\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
        "\n  private static func ",
      ]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }
}
