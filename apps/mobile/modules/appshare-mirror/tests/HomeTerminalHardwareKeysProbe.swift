import Foundation

// Offline probe for the iOS Home Terminal's hardware-key table (no view,
// device, IME or keyboard):
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalHardwareKeys.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalHardwareKeysProbe.swift \
//     -o /tmp/HomeTerminalHardwareKeysProbe && /tmp/HomeTerminalHardwareKeysProbe
//
// The reported gap: a hardware keyboard sent only Ctrl+C. Every Ctrl+letter,
// Ctrl+[ ] \ and space, Shift+Tab and the modified arrows must reach the Mac
// exactly as the terminal expects. Cmd chords stay with iPadOS.

@main
private struct HomeTerminalHardwareKeysProbe {
  static func main() {
    // Every Ctrl+letter, not just C.
    for (offset, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
      let expected = String(UnicodeScalar(UInt8(offset + 1)))
      expect(sequence(.character(letter), .control) == expected, "Ctrl+\(letter)")
    }
    expect(sequence(.character("["), .control) == "\u{1B}", "Ctrl+[")
    expect(sequence(.character("]"), .control) == "\u{1D}", "Ctrl+]")
    expect(sequence(.character("\\"), .control) == "\u{1C}", "Ctrl+\\")
    // The system owns Ctrl+Space (input source); Ctrl+@ is the NUL chord.
    expect(sequence(.character(" "), .control) == nil, "Ctrl+space is not claimed")
    expect(sequence(.character("@"), .control) == "\u{0}", "Ctrl+@")
    expect(sequence(.character("^"), .control) == "\u{1E}", "Ctrl+^")
    expect(sequence(.character("_"), .control) == "\u{1F}", "Ctrl+_")
    expect(sequence(.character("-"), .control) == "\u{1F}", "Ctrl+-")
    expect(sequence(.character("?"), .control) == "\u{7F}", "Ctrl+?")
    // Shift with Ctrl is the same byte (a shifted key may arrive uppercase).
    expect(sequence(.character("A"), [.control, .shift]) == "\u{1}", "Ctrl+Shift+A")

    // Arrows carry xterm's modifier parameter: 1 + Shift + 2·Alt + 4·Ctrl.
    expect(sequence(.up) == "\u{1B}[A")
    expect(sequence(.down) == "\u{1B}[B")
    expect(sequence(.right) == "\u{1B}[C")
    expect(sequence(.left) == "\u{1B}[D")
    expect(sequence(.up, .shift) == "\u{1B}[1;2A")
    expect(sequence(.up, .alternate) == "\u{1B}[1;3A")
    expect(sequence(.up, .control) == "\u{1B}[1;5A")
    expect(sequence(.up, [.shift, .alternate]) == "\u{1B}[1;4A")
    expect(sequence(.up, [.shift, .control]) == "\u{1B}[1;6A")
    expect(sequence(.up, [.alternate, .control]) == "\u{1B}[1;7A")
    expect(sequence(.up, [.shift, .alternate, .control]) == "\u{1B}[1;8A")
    expect(sequence(.left, .control) == "\u{1B}[1;5D")
    expect(sequence(.right, .alternate) == "\u{1B}[1;3C")
    // DECCKM: application cursor keys use SS3 for a plain arrow only; a
    // modified arrow keeps CSI 1;<mod> in either mode.
    expect(sequence(.up, cursorKeysApplication: true) == "\u{1B}OA")
    expect(sequence(.left, cursorKeysApplication: true) == "\u{1B}OD")
    expect(sequence(.up, .control, cursorKeysApplication: true) == "\u{1B}[1;5A")

    // Tab and its back-tab; Escape; the hardware Forward Delete.
    expect(sequence(.tab) == "\t")
    expect(sequence(.tab, .shift) == "\u{1B}[Z")
    expect(sequence(.escape) == "\u{1B}")
    expect(sequence(.forwardDelete) == "\u{1B}[3~")

    // A combo with no terminal meaning sends nothing rather than a wrong byte.
    expect(sequence(.escape, .control) == nil, "Ctrl+Escape is not a terminal key")
    expect(sequence(.tab, .alternate) == nil, "Alt+Tab is the system's")
    expect(sequence(.character("1"), .control) == nil, "Ctrl+1 is not mapped")

    // Every registered combo maps: no dead row.
    for combo in HomeTerminalHardwareKeys.combos {
      expect(HomeTerminalHardwareKeys.sequence(for: combo) != nil, "dead combo \(combo)")
    }
    // Cmd chords are absent: only Shift, Alt and Ctrl are ever claimed.
    expect(
      HomeTerminalHardwareKeys.combos.allSatisfy {
        $0.modifiers.isSubset(of: [.shift, .alternate, .control])
      }, "a Cmd chord was claimed")

    // The view builds its commands from this table and encodes through it.
    let view = source("ios/HomeTerminalView.swift")
    expect(
      view.contains("HomeTerminalHardwareKeys.combos.map"),
      "the UIKeyCommands must come from the shared table")
    expect(
      view.contains("HomeTerminalHardwareKeys.sequence("),
      "a delivered hardware key must use the shared mapping")
    expect(
      view.contains("commands.append(command(\"v\", .command))"),
      "only the paste chord is captured beyond the table")
    let pasteBranch = "if input == \"v\", command.modifierFlags.contains(.command)"
    let commandGuard = "guard !command.modifierFlags.contains(.command) else { return }"
    expect(view.contains(pasteBranch), "Cmd+V must be claimed explicitly")
    expect(
      view.contains(commandGuard),
      "a delivered Cmd chord must be refused, not encoded as its bare key")
    if let pasteRange = view.range(of: pasteBranch), let guardRange = view.range(of: commandGuard) {
      expect(pasteRange.lowerBound < guardRange.lowerBound, "paste runs before the Cmd refusal")
      expect(
        view[pasteRange.upperBound..<guardRange.lowerBound].contains("onPaste?()"),
        "Cmd+V reaches the native paste instead of being dropped")
    }
    print(
      "PASS home terminal hardware keys: ctrl letters and symbols, modified arrows, no dead row")
  }

  private static func sequence(
    _ key: HomeTerminalHardwareKeys.Key,
    _ modifiers: HomeTerminalHardwareKeys.Modifiers = [],
    cursorKeysApplication: Bool = false
  ) -> String? {
    HomeTerminalHardwareKeys.sequence(
      for: .init(key: key, modifiers: modifiers),
      cursorKeysApplication: cursorKeysApplication)
  }

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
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
}
