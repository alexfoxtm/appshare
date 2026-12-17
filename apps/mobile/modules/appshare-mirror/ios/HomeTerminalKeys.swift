/// The paired-Mac Terminal strip's exact bytes and its one-shot modifiers,
/// kept pure so `tests/HomeTerminalKeysProbe.swift` can prove every key
/// offline. Arrows follow DECCKM: a full-screen program that enables
/// application cursor keys expects `ESC O A`, a shell in normal mode `ESC [ A`.
/// A modified arrow is `CSI 1;<mod> A` in both modes.
enum HomeTerminalKeys {
  enum Modifier: String, Equatable {
    case none
    case ctrl
    case meta
  }

  /// Every fixed key the module admits. Modifier toggles and the two local
  /// actions are here too because they share the same ordered sequence.
  static let keys: Set<String> = [
    "up", "down", "left", "right", "esc", "cmd", "ctrl", "tab", "clear", "tilde", "pipe",
    "slash", "dash", "keyboard", "paste",
  ]

  private static let arrowFinal: [String: Character] = [
    "up": "A", "down": "B", "right": "C", "left": "D",
  ]

  /// The unmodified bytes for one key, or nil for a local action.
  static func base(_ key: String, cursorKeysApplication: Bool) -> String? {
    switch key {
    case "up", "down", "left", "right":
      guard let final = arrowFinal[key] else { return nil }
      return cursorKeysApplication ? "\u{1B}O\(final)" : "\u{1B}[\(final)"
    case "esc": return "\u{1B}"
    case "tab": return "\t"
    case "tilde": return "~"
    case "pipe": return "|"
    case "slash": return "/"
    case "dash": return "-"
    default: return nil
    }
  }

  /// A second press of the latched modifier releases it; another replaces it.
  static func toggled(_ current: Modifier, key: String) -> Modifier {
    let target: Modifier = key == "cmd" ? .meta : key == "ctrl" ? .ctrl : .none
    return current == target ? .none : target
  }

  /// The one-shot modifier meeting the next user input. nil suppresses it:
  /// Cmd+V is the host paste chord, and this Terminal never forwards it.
  static func apply(_ modifier: Modifier, to text: String) -> String? {
    guard modifier != .none else { return text }
    if modifier == .meta, text.lowercased() == "v" { return nil }
    if let final = arrowFinalByte(text) {
      return "\u{1B}[1;\(modifier == .ctrl ? 5 : 3)\(final)"
    }
    if modifier == .ctrl { return applyCtrl(text) }
    return "\u{1B}" + text
  }

  /// The legacy Ctrl encoding: a letter becomes its C0 byte, controls as xterm.
  static func applyCtrl(_ input: String) -> String {
    guard let first = input.first else { return input }
    let rest = String(input.dropFirst())
    let lower = String(first).lowercased()
    if lower.count == 1, lower >= "a", lower <= "z", let scalar = lower.unicodeScalars.first,
      let mapped = UnicodeScalar(scalar.value - 96)
    {
      return String(Character(mapped)) + rest
    }
    switch first {
    case "@", " ": return "\u{0}" + rest
    case "[": return "\u{1B}" + rest
    case "\\": return "\u{1C}" + rest
    case "]": return "\u{1D}" + rest
    case "^": return "\u{1E}" + rest
    case "_": return "\u{1F}" + rest
    case "?": return "\u{7F}" + rest
    default: return input
    }
  }

  /// The final byte of an arrow sequence in either mode, or nil.
  private static func arrowFinalByte(_ text: String) -> Character? {
    let scalars = Array(text.unicodeScalars)
    guard scalars.count == 3, scalars[0] == "\u{1B}", scalars[1] == "[" || scalars[1] == "O"
    else { return nil }
    let final = Character(scalars[2])
    guard "ABCD".contains(final) else { return nil }
    return final
  }
}
