import UIKit

// Offline Mac Catalyst probe for TerminalHardwareKeyEncoder. It runs on this Mac,
// never on a device: only the command table and the pure sequence mapping are
// built and read, with no view, window, app bundle or event.
//
// The two delete keys are deliberately different: hardware Forward Delete is the
// DEL character U+007F and means the terminal's ESC[3~, while UIKit's
// UIKeyCommand.inputDelete constant is the Backspace key (U+0008) and must stay
// with the text system, which already turns it into a backward delete.
//
// xcrun swiftc -target arm64-apple-ios17.0-macabi \
//   -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
//   -F "$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport/System/Library/Frameworks" \
//   apps/mobile/modules/t3-terminal/ios/TerminalHardwareKeyEncoder.swift \
//   apps/mobile/modules/t3-terminal/tests/TerminalHardwareKeyEncoderProbe.swift \
//   -o /tmp/TerminalHardwareKeyEncoderProbe && /tmp/TerminalHardwareKeyEncoderProbe

private final class Target: NSObject {
  @objc func key(_ command: UIKeyCommand) {}
}

@main
struct TerminalHardwareKeyEncoderProbe {
  static func main() {
    var checks = 0
    func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
      precondition(condition, message())
      checks += 1
    }

    let commands = TerminalHardwareKeyEncoder.makeKeyCommands(action: #selector(Target.key(_:)))
    let inputs = commands.compactMap(\.input)

    // The trap this probe exists for: Apple's "Delete" constant is Backspace.
    check(UIKeyCommand.inputDelete == "\u{8}", "UIKeyCommand.inputDelete is Backspace")
    check(
      !inputs.contains(UIKeyCommand.inputDelete),
      "Backspace stays with the text system, never captured as Forward Delete")
    check(inputs.contains("\u{7F}"), "the hardware Forward Delete key is captured")
    let forwardCommand = commands.first { $0.input == "\u{7F}" }
    check(forwardCommand?.modifierFlags.isEmpty == true, "Forward Delete rides no modifier")

    // Forward Delete is the terminal's ESC[3~, never a Backspace DEL.
    check(
      TerminalHardwareKeyEncoder.sequence(input: "\u{7F}", modifiers: []) == "\u{1B}[3~",
      "Forward Delete is ESC[3~")
    check(
      TerminalHardwareKeyEncoder.sequence(input: "\u{7F}", modifiers: []) != "\u{7F}",
      "Forward Delete is never sent as the Backspace DEL byte")
    check(
      TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputDelete, modifiers: []) == nil,
      "Backspace is not remapped by the encoder")

    // DECCKM: application cursor keys use SS3 for a plain arrow.
    check(
      TerminalHardwareKeyEncoder.sequence(
        input: UIKeyCommand.inputUpArrow, modifiers: [], cursorKeysApplication: true) == "\u{1B}OA")
    check(
      TerminalHardwareKeyEncoder.sequence(
        input: UIKeyCommand.inputLeftArrow, modifiers: [], cursorKeysApplication: true) == "\u{1B}OD")

    // The mappings that already existed stay exactly as they were.
    check(TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputEscape, modifiers: []) == "\u{1B}")
    check(TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputUpArrow, modifiers: []) == "\u{1B}[A")
    check(TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputDownArrow, modifiers: []) == "\u{1B}[B")
    check(TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputRightArrow, modifiers: []) == "\u{1B}[C")
    check(TerminalHardwareKeyEncoder.sequence(input: UIKeyCommand.inputLeftArrow, modifiers: []) == "\u{1B}[D")
    check(TerminalHardwareKeyEncoder.sequence(input: "\t", modifiers: []) == "\t")
    check(TerminalHardwareKeyEncoder.sequence(input: "\t", modifiers: .shift) == "\u{1B}[Z")
    check(TerminalHardwareKeyEncoder.sequence(input: "a", modifiers: .control) == "\u{1}")
    check(TerminalHardwareKeyEncoder.sequence(input: "A", modifiers: [.control, .shift]) == "\u{1}")
    check(TerminalHardwareKeyEncoder.sequence(input: "?", modifiers: .control) == "\u{7F}")
    check(TerminalHardwareKeyEncoder.sequence(input: " ", modifiers: .control) == "\u{0}")
    check(TerminalHardwareKeyEncoder.sequence(input: "a", modifiers: []) == nil, "plain typing is not encoded")

    // Every registered command is one the mapping knows; none is dead.
    for command in commands {
      let input = command.input ?? ""
      check(
        TerminalHardwareKeyEncoder.sequence(input: input, modifiers: command.modifierFlags) != nil,
        "registered command \(input.debugDescription) \(command.modifierFlags) has no sequence")
    }

    print("TERMINAL HARDWARE KEY ENCODER PROBE: \(checks) assertions passed")
  }
}
