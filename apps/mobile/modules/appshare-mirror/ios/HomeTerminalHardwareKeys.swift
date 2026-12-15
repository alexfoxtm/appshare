import Foundation

/// The hardware-keyboard combos the iOS Home Terminal claims, and the bytes the
/// terminal expects for them.
///
/// The Android Terminal already forwards Ctrl with every letter, Shift+Tab and
/// the modified arrows; iOS captured only Ctrl+C. Cmd chords are deliberately
/// absent: iPadOS owns them (Cmd+V is captured by the view only to be dropped,
/// never forwarded). Pure data and mapping, so the probe proves every row;
/// `HomeTerminalView` turns `combos` into UIKeyCommands.
enum HomeTerminalHardwareKeys {
  struct Modifiers: OptionSet, Hashable {
    let rawValue: Int

    static let shift = Modifiers(rawValue: 1 << 0)
    static let alternate = Modifiers(rawValue: 1 << 1)
    static let control = Modifiers(rawValue: 1 << 2)
  }

  enum Key: Hashable {
    case up, down, right, left
    case tab, escape, forwardDelete
    case character(Character)
  }

  struct Combo: Hashable {
    let key: Key
    let modifiers: Modifiers
  }

  /// Ctrl covers every letter plus the symbols a terminal maps, each claimed
  /// plain and with Shift (a shifted key may arrive uppercase). Space is
  /// absent: iPadOS owns Ctrl+Space (input source), and Ctrl+@ is NUL.
  private static let controlCharacters: [Character] = Array("abcdefghijklmnopqrstuvwxyz@[\\]^_-?")

  static let combos: [Combo] = {
    var combos: [Combo] = [
      Combo(key: .escape, modifiers: []),
      Combo(key: .tab, modifiers: []),
      Combo(key: .tab, modifiers: .shift),
      Combo(key: .forwardDelete, modifiers: []),
    ]
    for key in [Key.up, .down, .right, .left] {
      for bits in 0..<8 {
        var modifiers: Modifiers = []
        if bits & 1 != 0 { modifiers.insert(.shift) }
        if bits & 2 != 0 { modifiers.insert(.alternate) }
        if bits & 4 != 0 { modifiers.insert(.control) }
        combos.append(Combo(key: key, modifiers: modifiers))
      }
    }
    for character in controlCharacters {
      combos.append(Combo(key: .character(character), modifiers: .control))
      combos.append(Combo(key: .character(character), modifiers: [.control, .shift]))
    }
    return combos
  }()

  static func sequence(for combo: Combo, cursorKeysApplication: Bool = false) -> String? {
    switch combo.key {
    case .up, .down, .right, .left:
      let final: Character
      switch combo.key {
      case .up: final = "A"
      case .down: final = "B"
      case .right: final = "C"
      default: final = "D"
      }
      // xterm's modifier parameter: 1 + Shift + 2·Alt + 4·Ctrl.
      let parameter = 1
        + (combo.modifiers.contains(.shift) ? 1 : 0)
        + (combo.modifiers.contains(.alternate) ? 2 : 0)
        + (combo.modifiers.contains(.control) ? 4 : 0)
      if parameter == 1 {
        // DECCKM: a full-screen program that enables application cursor keys expects SS3.
        return cursorKeysApplication ? "\u{1B}O\(final)" : "\u{1B}[\(final)"
      }
      return "\u{1B}[1;\(parameter)\(final)"
    case .tab:
      if combo.modifiers.isEmpty { return "\t" }
      if combo.modifiers == .shift { return "\u{1B}[Z" }
      return nil
    case .escape:
      return combo.modifiers.isEmpty ? "\u{1B}" : nil
    case .forwardDelete:
      return combo.modifiers.isEmpty ? "\u{1B}[3~" : nil
    case .character(let character):
      guard combo.modifiers.contains(.control),
        combo.modifiers.isSubset(of: [.control, .shift])
      else { return nil }
      return controlSequence(character)
    }
  }

  private static func controlSequence(_ character: Character) -> String? {
    let lower = Character(String(character).lowercased())
    if let ascii = lower.asciiValue, ascii >= 97, ascii <= 122 {
      return String(UnicodeScalar(ascii - 96))
    }
    switch lower {
    case "@": return "\u{0}"
    case "[": return "\u{1B}"
    case "\\": return "\u{1C}"
    case "]": return "\u{1D}"
    case "^": return "\u{1E}"
    case "_", "-": return "\u{1F}"
    case "?": return "\u{7F}"
    default: return nil
    }
  }
}
