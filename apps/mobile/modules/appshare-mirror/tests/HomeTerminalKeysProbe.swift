// Offline synthetic probe for HomeTerminalKeys. It opens no socket, starts no
// shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalKeys.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalKeysProbe.swift \
//     -o /tmp/HomeTerminalKeysProbe && /tmp/HomeTerminalKeysProbe

import Foundation

@main
private struct HomeTerminalKeysProbe {
  private static let ESC = "\u{1B}"

  static func main() {
    baseTable()
    modifierTable()
    modifierToggle()
    controlTable()
    print("PASS terminal key table, cursor-key modes, one-shot modifiers and clear paths")
  }

  private static func expect(_ value: String?, _ expected: String?, _ label: String) {
    precondition(value == expected, "\(label): got \(value.map(debug) ?? "nil"), want \(expected.map(debug) ?? "nil")")
  }

  private static func debug(_ value: String) -> String {
    value.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? String(format: "\\x%02x", $0.value) : String($0) }.joined()
  }

  /// Every fixed key in both cursor keys modes: the exact bytes.
  private static func baseTable() {
    let normal: [String: String] = [
      "up": "\(ESC)[A", "down": "\(ESC)[B", "right": "\(ESC)[C", "left": "\(ESC)[D",
      "esc": ESC, "tab": "\t", "tilde": "~", "pipe": "|", "slash": "/", "dash": "-",
    ]
    let application: [String: String] = [
      "up": "\(ESC)OA", "down": "\(ESC)OB", "right": "\(ESC)OC", "left": "\(ESC)OD",
      "esc": ESC, "tab": "\t", "tilde": "~", "pipe": "|", "slash": "/", "dash": "-",
    ]
    for (key, expected) in normal {
      expect(HomeTerminalKeys.base(key, cursorKeysApplication: false), expected, "normal \(key)")
      expect(HomeTerminalKeys.base(key, cursorKeysApplication: true), application[key], "application \(key)")
    }
    // Local actions are not sequences.
    for key in ["cmd", "ctrl", "clear", "keyboard"] {
      expect(HomeTerminalKeys.base(key, cursorKeysApplication: false), nil, "action \(key)")
    }
  }

  /// The one-shot modifier on every fixed key, in both modes.
  private static func modifierTable() {
    for application in [false, true] {
      let up = application ? "\(ESC)OA" : "\(ESC)[A"
      let down = application ? "\(ESC)OB" : "\(ESC)[B"
      expect(
        HomeTerminalKeys.apply(.ctrl, to: up), "\(ESC)[1;5A", "ctrl up application=\(application)")
      expect(
        HomeTerminalKeys.apply(.meta, to: up), "\(ESC)[1;3A", "meta up application=\(application)")
      expect(
        HomeTerminalKeys.apply(.ctrl, to: down), "\(ESC)[1;5B", "ctrl down application=\(application)")
      expect(HomeTerminalKeys.apply(.meta, to: "\(ESC)[D"), "\(ESC)[1;3D", "meta left")
      // Modified arrows are mode-independent: the final byte is all that stays.
      expect(HomeTerminalKeys.apply(.ctrl, to: "\(ESC)OC"), "\(ESC)[1;5C", "ctrl right application")
      // Ctrl and Meta on ordinary keys.
      expect(HomeTerminalKeys.apply(.ctrl, to: "a"), "\u{01}", "ctrl a")
      expect(HomeTerminalKeys.apply(.meta, to: "a"), "\(ESC)a", "meta a")
      expect(HomeTerminalKeys.apply(.ctrl, to: "\t"), "\t", "ctrl tab keeps tab")
      expect(HomeTerminalKeys.apply(.meta, to: "\t"), "\(ESC)\t", "meta tab")
      expect(HomeTerminalKeys.apply(.ctrl, to: ESC), ESC, "ctrl esc keeps esc")
      // Cmd+V is the host paste chord and is swallowed, never forwarded.
      expect(HomeTerminalKeys.apply(.meta, to: "v"), nil, "meta v swallowed")
      expect(HomeTerminalKeys.apply(.ctrl, to: "v"), "\u{16}", "ctrl v forwarded")
      // No modifier: the bytes pass through.
      expect(HomeTerminalKeys.apply(.none, to: up), up, "no modifier")
    }
  }

  /// Apply then clear: one press arms, a second releases, another replaces.
  private static func modifierToggle() {
    var modifier = HomeTerminalKeys.toggled(.none, key: "cmd")
    precondition(modifier == .meta, "cmd arms meta")
    modifier = HomeTerminalKeys.toggled(modifier, key: "cmd")
    precondition(modifier == .none, "cmd again clears it")
    modifier = HomeTerminalKeys.toggled(modifier, key: "ctrl")
    precondition(modifier == .ctrl, "ctrl arms ctrl")
    modifier = HomeTerminalKeys.toggled(modifier, key: "cmd")
    precondition(modifier == .meta, "cmd replaces ctrl")
    modifier = HomeTerminalKeys.toggled(modifier, key: "ctrl")
    precondition(modifier == .ctrl, "ctrl replaces cmd")
    modifier = HomeTerminalKeys.toggled(modifier, key: "ctrl")
    precondition(modifier == .none, "ctrl again clears it")
  }

  private static func controlTable() {
    let table: [(String, String)] = [
      ("a", "\u{01}"), ("z", "\u{1A}"), ("@", "\u{00}"), (" ", "\u{00}"), ("[", ESC),
      ("\\", "\u{1C}"), ("]", "\u{1D}"), ("^", "\u{1E}"), ("_", "\u{1F}"), ("?", "\u{7F}"),
      ("1", "1"),
    ]
    for (input, expected) in table {
      expect(HomeTerminalKeys.applyCtrl(input), expected, "ctrl \(input)")
    }
  }
}
