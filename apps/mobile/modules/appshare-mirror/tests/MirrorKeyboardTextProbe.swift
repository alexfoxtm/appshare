import Foundation

// Offline probe for the hidden iOS keyboard field's text pipeline
// (MirrorKeyboardText.swift) and its UIKit glue, with no view, device, IME or
// socket. A field model applies the delegate callbacks in the orders UIKit can
// produce and records exactly what leaves for the Mac:
//
// - a commit that unmarks the IME before the delegate sees it must deliver the
//   commit once, never the old composition after it;
// - a commit seen while the composition is still marked is applied locally and
//   delivered once when UIKit unmarks it;
// - held text leaves before a Return edge, and a Return that commits the IME
//   is consumed by that commit exactly like the hardware key;
// - ordinary typing is one text event per keystroke, never a second one from
//   the selection callback;
// - a backspace on an empty field is still a real HID edge.
//
// The field itself is a UIKit subclass and cannot be instantiated offline, so
// its exact wiring is audited in the source as well.
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorKeyboardText.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorKeyboardTextProbe.swift \
//     -o /tmp/MirrorKeyboardTextProbe && /tmp/MirrorKeyboardTextProbe

/// One event that left for the Mac, reduced to what this probe asserts.
private enum Sent: Equatable {
  case text(String)
  case key(UInt32, Bool)

  init(_ input: MirrorInput) {
    switch input {
    case let .text(value): self = .text(value)
    case let .key(usage, down, _): self = .key(usage, down)
    case .pointer, .scroll:
      preconditionFailure("the keyboard never sends \(input)")
    }
  }
}

/// The field as UIKit drives it: text and marked range, the bridge's plan, and
/// what the Mac received in order.
private final class Field {
  var text = ""
  var marked: NSRange?
  private(set) var sent: [Sent] = []

  /// `shouldChangeCharactersIn`. UIKit applies the edit only when the bridge
  /// accepts it; a refused edit leaves the text as it was (the bridge may ask
  /// for it to be cleared).
  func edit(_ range: NSRange, _ replacement: String) {
    let plan = MirrorKeyboardText.edit(
      fieldText: text, marked: marked != nil, range: range, replacement: replacement)
    if plan.acceptEdit {
      text = (text as NSString).replacingCharacters(in: range, with: replacement)
    } else if plan.clearField {
      text = ""
    }
    sent += plan.events.map(Sent.init)
  }

  /// `textFieldDidChangeSelection`, which UIKit sends after a text or
  /// selection change.
  func selectionCallback() {
    let plan = MirrorKeyboardText.selection(fieldText: text, marked: marked != nil)
    if plan.clearField { text = "" }
    sent += plan.events.map(Sent.init)
  }

  /// `textFieldShouldReturn`.
  func returnCallback() {
    let plan = MirrorKeyboardText.returnKey(fieldText: text, marked: marked != nil)
    if plan.clearField { text = "" }
    sent += plan.events.map(Sent.init)
  }
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func run() {
    ordinaryTypingIsImmediateAndDeliveredOnce()
    commitAfterUnmarkDeliversOnlyTheCommit()
    commitBeforeUnmarkDeliversOnlyTheCommit()
    commitIsNeverDeliveredTwice()
    backspaceWithHeldTextEditsItInsteadOfReplayingIt()
    backspaceThatEmptiesHeldTextSendsNothing()
    backspaceOnEmptyFieldIsARealEdge()
    outOfBoundsRangeIsClampedNotTrapped()
    returnWhileMarkedDeliversTheCompositionFirst()
    returnWithHeldTextKeepsTheOrder()
    markedEditsStayLocal()
    bridgeGlueHasNoDeferral()
    bridgeGlueDrivesTheRule()
    print("MIRROR KEYBOARD TEXT PROBE: \(checks) assertions passed")
  }

  private func ordinaryTypingIsImmediateAndDeliveredOnce() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "a")
    field.selectionCallback()
    field.edit(NSRange(location: 0, length: 0), "b")
    field.selectionCallback()
    check(field.sent == [.text("a"), .text("b")], "one event per keystroke: \(field.sent)")
    check(field.text.isEmpty, "the field holds nothing after delivery")
  }

  /// The reported bug: the IME unmarks the composition, then the delegate sees
  /// the commit. Delivering the commit and leaving the old composition in the
  /// field lets the selection callback replay it after the commit.
  private func commitAfterUnmarkDeliversOnlyTheCommit() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.marked = nil
    field.edit(NSRange(location: 0, length: 2), "日本")
    field.selectionCallback()
    check(field.sent == [.text("日本")], "the old composition must not follow the commit: \(field.sent)")
    check(field.text.isEmpty)
  }

  /// The other order: the delegate runs while UIKit still owns the marked
  /// range, so UIKit applies the edit and the commit is read after unmarking.
  private func commitBeforeUnmarkDeliversOnlyTheCommit() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.edit(NSRange(location: 0, length: 2), "日本")
    field.marked = nil
    field.selectionCallback()
    check(field.sent == [.text("日本")], "the commit leaves once: \(field.sent)")
    check(field.text.isEmpty)
  }

  private func commitIsNeverDeliveredTwice() {
    let field = Field()
    field.text = "abc"
    field.marked = nil
    field.edit(NSRange(location: 0, length: 3), "abd")
    field.selectionCallback()
    field.selectionCallback()
    check(field.sent == [.text("abd")], "later callbacks have nothing to replay: \(field.sent)")
  }

  /// A backspace after unmark edits the held text: the Mac never saw it, so it
  /// must not receive the old text after the key edge.
  private func backspaceWithHeldTextEditsItInsteadOfReplayingIt() {
    let field = Field()
    field.text = "にほ"
    field.marked = nil
    field.edit(NSRange(location: 1, length: 1), "")
    field.selectionCallback()
    check(field.sent == [.text("に")], "the held text is edited, not replayed: \(field.sent)")
    check(field.text.isEmpty)
  }

  /// A backspace that empties held text deletes nothing on the Mac: that text
  /// was never delivered, so there is no remote character to remove.
  private func backspaceThatEmptiesHeldTextSendsNothing() {
    let field = Field()
    field.text = "a"
    field.marked = nil
    field.edit(NSRange(location: 0, length: 1), "")
    field.selectionCallback()
    check(field.sent.isEmpty, "the Mac never saw the text, so nothing is deleted: \(field.sent)")
    check(field.text.isEmpty)
  }

  /// Once typed text has left, the field is empty and a backspace still owes
  /// the Mac a real key edge.
  private func backspaceOnEmptyFieldIsARealEdge() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 1), "")
    check(
      field.sent == [.key(MirrorHID.backspace, true), .key(MirrorHID.backspace, false)],
      "an empty field still deletes on the Mac: \(field.sent)")
  }

  /// A range UIKit reports beyond the field must not trap in
  /// NSString.replacingCharacters.
  private func outOfBoundsRangeIsClampedNotTrapped() {
    let field = Field()
    field.text = "ab"
    field.edit(NSRange(location: 1, length: 5), "c")
    check(field.sent == [.text("ac")], "the range is clamped to the field: \(field.sent)")
  }

  /// Return while the IME owns the composition: the composition is the text the
  /// user meant, so it leaves first and the Return is consumed by the commit,
  /// exactly as UIKit consumes the hardware key.
  private func returnWhileMarkedDeliversTheCompositionFirst() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.returnCallback()
    check(field.sent == [.text("にほ")], "no key may overtake the composition: \(field.sent)")
    check(field.text.isEmpty)
    field.returnCallback()
    check(
      field.sent == [
        .text("にほ"), .key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false),
      ], "the next Return, with nothing held, is a real key: \(field.sent)")
  }

  private func returnWithHeldTextKeepsTheOrder() {
    let field = Field()
    field.text = "abc"
    field.marked = nil
    field.returnCallback()
    check(
      field.sent == [
        .text("abc"), .key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false),
      ], "held text leaves before Return: \(field.sent)")
  }

  /// Marked text is the IME's: the bridge accepts the local edit and sends
  /// nothing until the composition is committed.
  private func markedEditsStayLocal() {
    let field = Field()
    field.text = "に"
    field.marked = NSRange(location: 0, length: 1)
    field.edit(NSRange(location: 1, length: 0), "ほ")
    field.selectionCallback()
    check(field.sent.isEmpty, "marked text never leaves: \(field.sent)")
    check(field.text == "にほ", "UIKit keeps the composition: \(field.text)")
  }

  /// Nothing on the send path may defer, coalesce or reorder: no queue, timer,
  /// task or detached hop between the callback and the send.
  private func bridgeGlueHasNoDeferral() {
    let bridge = source("ios/MirrorKeyboardBridge.swift")
    for forbidden in [
      "DispatchQueue", "asyncAfter", "Timer", "Task {", "Task.detached", "debounce",
      "coalesc", "performSelector",
    ] {
      check(!bridge.contains(forbidden), "the send path must not use \(forbidden)")
    }
  }

  /// The UIKit glue is thin: both text callbacks and Return go through the
  /// tested rule, the plan decides whether the field is cleared, and the
  /// press partition is told when the IME owns the keyboard.
  private func bridgeGlueDrivesTheRule() {
    let bridge = source("ios/MirrorKeyboardBridge.swift")

    let edit = memberBody(bridge, "func textField(\n    _ textField: UITextField, shouldChangeCharactersIn")
    check(edit.contains("MirrorKeyboardText.edit("), "shouldChange must use the rule")
    check(edit.contains("marked: textField.markedTextRange != nil"), "the rule sees marked state")
    check(edit.contains("if plan.clearField { textField.text = \"\" }"), "the plan clears the field")
    check(edit.contains("return plan.acceptEdit"), "the plan decides local editing")

    let selection = memberBody(bridge, "func textFieldDidChangeSelection(_ textField: UITextField)")
    check(selection.contains("MirrorKeyboardText.selection("), "selection must use the rule")
    check(selection.contains("if plan.clearField { textField.text = \"\" }"))

    let returned = memberBody(bridge, "func textFieldShouldReturn(_ textField: UITextField) -> Bool")
    check(returned.contains("MirrorKeyboardText.returnKey("), "Return must use the rule")
    check(returned.contains("if plan.clearField { textField.text = \"\" }"))

    let began = memberBody(bridge, "override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?)")
    check(
      began.contains("marked: markedTextRange != nil"),
      "a press while marked must be left to UIKit")

    let delete = memberBody(bridge, "override func deleteBackward()")
    check(delete.contains("markedTextRange == nil"), "backspace on an empty field is a HID edge")
    check(delete.contains("keyHandler?(MirrorHID.backspace, 0, true)"))
    check(delete.contains("keyHandler?(MirrorHID.backspace, 0, false)"))
  }

  private func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The text from `signature` to the next member declaration.
  private func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next =
      [
        "\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
        "\n  private static func ", "\n  override func ", "\n  var ",
      ]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }
}

@main
private struct MirrorKeyboardTextProbe {
  static func main() {
    Probe().run()
  }
}
