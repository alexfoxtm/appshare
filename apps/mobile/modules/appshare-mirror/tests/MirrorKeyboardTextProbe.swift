import Foundation

// Offline probe for the hidden iOS keyboard field's text pipeline
// (MirrorKeyboardText.swift), with no view, device, IME or socket. A field
// model applies the delegate callbacks in the orders UIKit can produce and
// records exactly what leaves for the Mac:
//
// - a commit that unmarks the IME before the delegate sees it delivers the
//   commit once, never the old composition after it;
// - a commit seen while the composition is still marked is applied locally and
//   delivered once when UIKit unmarks it;
// - marked edits never leave;
// - a backspace edits held (never delivered) text instead of deleting a Mac
//   character, and an empty field still owes the Mac a real key edge;
// - held text leaves before a Return edge, and Return while composing is the
//   IME's, never a Mac key;
// - one long commit is cut into bounded events the pacer can take.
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
    if plan.acceptEdit {
      // UIKit handles the key: the IME commits, then unmarks.
      marked = nil
    } else if plan.clearField {
      text = ""
    }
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
    markedEditsStayLocal()
    commitAfterUnmarkDeliversOnlyTheCommit()
    commitBeforeUnmarkDeliversOnlyTheCommit()
    backspaceWithHeldTextEditsItInsteadOfReplayingIt()
    backspaceOnEmptyFieldIsARealEdge()
    returnWithHeldTextKeepsTheOrder()
    returnWhileMarkedIsTheImes()
    longCommitIsCutForThePacer()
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

  /// A backspace after unmark edits the held text: the Mac never saw it, so it
  /// must not receive the old text after a key edge.
  private func backspaceWithHeldTextEditsItInsteadOfReplayingIt() {
    let field = Field()
    field.text = "にほ"
    field.marked = nil
    field.edit(NSRange(location: 1, length: 1), "")
    field.selectionCallback()
    check(field.sent == [.text("に")], "the held text is edited, not replayed: \(field.sent)")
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

  /// Return while the IME owns the composition is the IME's key: the Mac sees
  /// no key, and the committed composition leaves once through the selection
  /// callback, exactly as it does for any other commit.
  private func returnWhileMarkedIsTheImes() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.returnCallback()
    check(field.sent.isEmpty, "no key may reach the Mac while composing: \(field.sent)")
    field.selectionCallback()
    check(field.sent == [.text("にほ")], "the commit leaves once: \(field.sent)")
    check(field.text.isEmpty)
    field.returnCallback()
    check(
      field.sent == [
        .text("にほ"), .key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false),
      ], "a Return with nothing composing is a real key: \(field.sent)")
  }

  /// The pacer takes text runs of at most 8 KiB and a key as a down/up pair in
  /// order: one long commit is cut, never sent as one over-bound event.
  private func longCommitIsCutForThePacer() {
    let field = Field()
    let long = String(repeating: "a", count: 9_000)
    field.edit(NSRange(location: 0, length: 0), long)
    var total = 0
    for sent in field.sent {
      guard case let .text(run) = sent else { return check(false, "only text: \(field.sent)") }
      total += run.utf8.count
      check(run.utf8.count <= MirrorCommittedText.maxTextBytes, "each run is bounded")
    }
    check(total == long.utf8.count, "nothing is lost or doubled: \(total)")
    check(field.sent.count > 1, "the run is cut: \(field.sent.count)")

    let typed = Field()
    typed.edit(NSRange(location: 0, length: 0), "ab\ncd")
    check(
      typed.sent == [
        .text("ab"), .key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false),
        .text("cd"),
      ], "a key stays between its text, down before up: \(typed.sent)")
  }

  /// The UIKit glue is thin: every text callback goes through the tested rule,
  /// and the press partition is told when the IME owns the keyboard.
  private func bridgeGlueDrivesTheRule() {
    let bridge = source("ios/MirrorKeyboardBridge.swift")
    check(bridge.contains("MirrorKeyboardText.edit("), "shouldChange must use the rule")
    check(bridge.contains("MirrorKeyboardText.selection("), "selection must use the rule")
    check(bridge.contains("MirrorKeyboardText.returnKey("), "Return must use the rule")
    check(
      bridge.contains("marked: markedTextRange != nil"),
      "a press while marked must be left to UIKit")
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
}

@main
private struct MirrorKeyboardTextProbe {
  static func main() {
    Probe().run()
  }
}
