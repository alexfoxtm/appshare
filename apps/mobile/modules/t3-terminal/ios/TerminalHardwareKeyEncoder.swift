import Foundation
import UIKit

/// Encodes hardware-keyboard combos that UITextField never surfaces through its
/// text-editing delegate (control combos, Escape, Tab, arrow keys, Forward Delete)
/// into the byte sequences a terminal expects.
///
/// Capture uses UIKeyCommand with `wantsPriorityOverSystemBehavior` rather than
/// `pressesBegan`: while a text field is first responder, iPadOS routes hardware key
/// events through the text-input system, which can consume presses before they reach
/// responder press callbacks. Registered key commands are matched deterministically
/// before that happens.
enum TerminalHardwareKeyEncoder {
  /// Characters that produce a control byte when combined with Ctrl.
  private static let controlInputs = "abcdefghijklmnopqrstuvwxyz@[\\]^_-? "

  /// Hardware Forward Delete. Never `UIKeyCommand.inputDelete`: that constant is
  /// the Backspace key (U+0008), which the text system already handles as a
  /// backward delete.
  static let forwardDeleteInput = "\u{7F}"

  static func makeKeyCommands(action: Selector) -> [UIKeyCommand] {
    var commands: [UIKeyCommand] = []

    let specialInputs = [
      UIKeyCommand.inputEscape,
      UIKeyCommand.inputUpArrow,
      UIKeyCommand.inputDownArrow,
      UIKeyCommand.inputLeftArrow,
      UIKeyCommand.inputRightArrow,
      "\t",
      forwardDeleteInput,
    ]
    for input in specialInputs {
      commands.append(makeCommand(input: input, modifierFlags: [], action: action))
    }
    commands.append(makeCommand(input: "\t", modifierFlags: .shift, action: action))

    for character in controlInputs {
      commands.append(makeCommand(input: String(character), modifierFlags: .control, action: action))
      commands.append(
        makeCommand(input: String(character), modifierFlags: [.control, .shift], action: action)
      )
    }

    return commands
  }

  private static func makeCommand(
    input: String,
    modifierFlags: UIKeyModifierFlags,
    action: Selector
  ) -> UIKeyCommand {
    let command = UIKeyCommand(input: input, modifierFlags: modifierFlags, action: action)
    command.wantsPriorityOverSystemBehavior = true
    return command
  }

  static func sequence(
    input: String, modifiers: UIKeyModifierFlags, cursorKeysApplication: Bool = false
  ) -> String? {
    switch input {
    case UIKeyCommand.inputEscape:
      return "\u{1B}"
    case UIKeyCommand.inputUpArrow:
      return cursorKeysApplication ? "\u{1B}OA" : "\u{1B}[A"
    case UIKeyCommand.inputDownArrow:
      return cursorKeysApplication ? "\u{1B}OB" : "\u{1B}[B"
    case UIKeyCommand.inputRightArrow:
      return cursorKeysApplication ? "\u{1B}OC" : "\u{1B}[C"
    case UIKeyCommand.inputLeftArrow:
      return cursorKeysApplication ? "\u{1B}OD" : "\u{1B}[D"
    case forwardDeleteInput:
      // The terminal's Forward Delete key; Backspace stays the text system's DEL.
      return "\u{1B}[3~"
    case "\t":
      return modifiers.contains(.shift) ? "\u{1B}[Z" : "\t"
    default:
      break
    }

    guard modifiers.contains(.control) else { return nil }
    guard let scalar = input.lowercased().unicodeScalars.first else { return nil }
    return controlSequence(for: scalar)
  }

  private static func controlSequence(for scalar: Unicode.Scalar) -> String? {
    switch scalar {
    case "a"..."z":
      return UnicodeScalar(scalar.value - 96).map(String.init)
    case " ", "@":
      return "\u{00}"
    case "[":
      return "\u{1B}"
    case "\\":
      return "\u{1C}"
    case "]":
      return "\u{1D}"
    case "^":
      return "\u{1E}"
    case "_", "-":
      return "\u{1F}"
    case "?":
      return "\u{7F}"
    default:
      return nil
    }
  }
}
