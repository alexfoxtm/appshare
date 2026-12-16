import Foundation

// Offline source audit of the iOS Home Terminal reply path (no view, socket,
// IME or device):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalReplyProbe.swift \
//     -o /tmp/HomeTerminalReplyProbe && /tmp/HomeTerminalReplyProbe
//
// A VT reply is terminal-generated protocol traffic, not user input: the
// Android session already forwards it while user input is suspended. On iOS
// the querying app on the Mac can wait forever if a CSI reply is dropped for
// the whole time another route covers the Terminal. The exact runtime behavior
// is only provable on a device with a Mac; this audits the wiring the way
// HomeTerminalViewerFocusProbe audits the viewer gate.

@main
private struct HomeTerminalReplyProbe {
  static func main() {
    let view = source("ios/HomeTerminalView.swift")
    expect(
      view.contains("onReply: { [weak self] data in self?.session?.sendReply(data) }"),
      "the renderer's replies must use the reply path, not the fenced user-input path")

    let session = source("ios/HomeTerminalSession.swift")
    let suspend = memberBody(session, "func suspendInput()")
    expect(
      suspend.contains("pendingInput.removeUserInput()"),
      "a suspension must drop only the queued user input")
    expect(
      !suspend.contains("pendingInput.removeAll()"),
      "a suspension must keep the queued VT replies")

    let reply = memberBody(session, "func sendReply(_ data: Data)")
    expect(
      !reply.contains("inputFence"),
      "a VT reply is not user input and must not be fenced by its episode")
    expect(
      reply.contains("owner.isCurrent(epoch)") && reply.contains("isAttached()"),
      "a reply still needs the exact current owner and its kept attachment")

    let drain = memberBody(session, "private func drainWrites() async")
    expect(
      drain.contains("pendingInput.first?.isReply"),
      "the writer must still serve a reply while user input is suspended")
    expect(
      drain.contains("requiresForeground: !isReply"),
      "only user input needs the foreground at the write")
    expect(
      drain.contains("return self.inputFence.allows(inputGenerationAtSend)"),
      "a queued user chunk must still be refused across a resume")
    expect(
      drain.contains("if isReply, !isAttached()"),
      "a reply refused by a temporary detach must stay queued, not end the session")
    print(
      "PASS home terminal replies: kept through a suspension, written for the kept attachment, user input still fenced"
    )
  }

  private static func expect(_ condition: Bool, _ message: String) {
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
