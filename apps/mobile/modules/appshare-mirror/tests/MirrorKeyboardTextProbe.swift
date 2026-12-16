import Foundation

// Offline probe for the hidden iOS keyboard field's text pipeline
// (MirrorKeyboardText.swift), with no view, device, IME or socket. A field
// model applies the delegate callbacks in the orders UIKit can produce and
// records exactly what leaves for the Mac. One case per review finding:
//
// 1. the first key of a composition is accepted, so the IME can mark it;
// 2. Korean replaces the last character: the Mac gets the fewest Backspaces,
//    counted by grapheme, then the new syllable;
// 3. a commit is delivered when the composition unmarks, without a key;
// 4. a plain key writes nothing back to the field (an empty field is never
//    assigned text);
// 5. a dictation correction rewrites the kept tail instead of duplicating it;
// and the older cases: empty-field Backspace, Return, bounded text.
//
// The field itself is a UIKit subclass and cannot be instantiated offline, so
// its exact wiring is audited in the source as well.
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorSpaces.swift \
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

private let backspaceTap: [Sent] = [.key(MirrorHID.backspace, true), .key(MirrorHID.backspace, false)]

/// The field as UIKit drives it: text and marked range, the bridge's tail, and
/// what the Mac received in order.
private final class Field {
  var text = ""
  var marked: NSRange?
  private(set) var sent: [Sent] = []
  /// Every write the bridge made to the field's text.
  private(set) var writes: [String] = []
  private var tail = ""

  /// `shouldChangeCharactersIn`. UIKit applies the edit only when accepted.
  func edit(_ range: NSRange, _ replacement: String) {
    let plan = MirrorKeyboardText.edit(
      fieldText: text, marked: marked != nil, range: range, replacement: replacement)
    if plan.accept {
      text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }
    sent += plan.events.map(Sent.init)
  }

  /// `.editingChanged` or `textFieldDidChangeSelection`.
  func change() {
    let plan = MirrorKeyboardText.delivery(fieldText: text, marked: marked != nil, tail: tail)
    tail = plan.tail
    if let value = plan.fieldText, value != text {
      text = value
      writes.append(value)
    }
    sent += plan.events.map(Sent.init)
  }

  /// `textFieldShouldReturn`; a consumed Return forgets the tail and field.
  func returnCallback() {
    let plan = MirrorKeyboardText.returnKey(marked: marked != nil)
    if plan.accept {
      // UIKit handles the key: the IME commits, then unmarks.
      marked = nil
    } else {
      tail = ""
      if !text.isEmpty {
        text = ""
        writes.append("")
      }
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
    firstKeyIsAcceptedSoACompositionCanStart()
    koreanJoinIsCorrectedWithFewestBackspaces()
    commitAtUnmarkIsDelivered()
    plainKeyWritesNothingBack()
    dictationCorrectionRewritesTheTail()
    contextIsBoundedButNeverCutMidSyllable()
    backspaceOnEmptyFieldIsARealEdge()
    returnWhileMarkedIsTheImes()
    returnEndsTheContext()
    longCommitIsCutForThePacer()
    bridgeGlueDrivesTheRule()
    print("MIRROR KEYBOARD TEXT PROBE: \(checks) assertions passed")
  }

  /// Finding 1: UIKit asks before it marks text, so the first key must be
  /// accepted; the letter leaves once, from the post-change read.
  private func firstKeyIsAcceptedSoACompositionCanStart() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "n")
    check(field.text == "n", "the first insert is applied: \(field.text)")
    check(field.sent.isEmpty, "nothing leaves before the change is read")
    field.marked = NSRange(location: 0, length: 1)
    field.change()
    check(field.sent.isEmpty, "marked text is the IME's: \(field.sent)")
    field.marked = nil
    field.edit(NSRange(location: 0, length: 1), "に")
    field.change()
    check(field.sent == [.text("に")], "the commit leaves once: \(field.sent)")
  }

  /// Finding 2: Korean replaces the previous character without marked text.
  /// Each replacement deletes the old syllable with one Backspace and sends
  /// the new one; the field keeps the syllable as context.
  private func koreanJoinIsCorrectedWithFewestBackspaces() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "ㅎ")
    field.change()
    check(field.sent == [.text("ㅎ")], "the jamo leaves: \(field.sent)")
    field.edit(NSRange(location: 0, length: 1), "하")
    field.change()
    check(
      field.sent == [.text("ㅎ")] + backspaceTap + [.text("하")],
      "one Backspace then the joined syllable: \(field.sent)")
    field.edit(NSRange(location: 0, length: 1), "한")
    field.change()
    check(
      field.sent.suffix(3) == ArraySlice(backspaceTap + [.text("한")]),
      "the final syllable replaces the last one: \(field.sent)")
    check(field.text == "한", "the field keeps the context: \(field.text)")
  }

  /// Finding 3: the composition unmarks without moving the caret; the commit
  /// is still read and delivered, not left for the next key.
  private func commitAtUnmarkIsDelivered() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.change()
    check(field.sent.isEmpty, "nothing leaves while marked")
    field.marked = nil
    field.change()
    check(field.sent == [.text("にほ")], "the unmarked commit leaves: \(field.sent)")
  }

  /// Finding 4: a plain key writes nothing back; an already empty field is
  /// never assigned text.
  private func plainKeyWritesNothingBack() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "a")
    field.change()
    check(field.sent == [.text("a")], "one tap, one character: \(field.sent)")
    check(field.writes.isEmpty, "no write-back for a plain key: \(field.writes)")
    let empty = Field()
    empty.change()
    check(empty.writes.isEmpty, "an empty field is not written: \(empty.writes)")
    check(empty.sent.isEmpty)
  }

  /// Finding 5: a dictation correction replaces earlier words. The Mac deletes
  /// the changed graphemes and retypes what follows the common prefix.
  private func dictationCorrectionRewritesTheTail() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "whether the weather")
    field.change()
    field.edit(NSRange(location: 14, length: 1), "")
    field.change()
    let fixed: [Sent] = Array(repeating: backspaceTap, count: 5).flatMap { $0 } + [.text("ther")]
    check(field.sent.suffix(fixed.count) == ArraySlice(fixed), "five Backspaces then the fix: \(field.sent)")
    check(field.text == "whether the wether", "the field holds the corrected text: \(field.text)")
  }

  /// The kept context is bounded for plain text, but a Hangul syllable being
  /// built by replacement is never cut: its next key needs the last character.
  private func contextIsBoundedButNeverCutMidSyllable() {
    let latin = Field()
    latin.edit(NSRange(location: 0, length: 0), String(repeating: "a", count: MirrorKeyboardText.maxContext + 1))
    latin.change()
    check(latin.writes == [""], "long plain context is dropped: \(latin.writes)")
    check(latin.text.isEmpty)

    let korean = Field()
    korean.edit(NSRange(location: 0, length: 0), String(repeating: "a", count: MirrorKeyboardText.maxContext) + "ㅎ")
    korean.change()
    check(korean.writes.isEmpty, "a syllable start is kept: \(korean.writes)")
    korean.edit(NSRange(location: MirrorKeyboardText.maxContext, length: 1), "하")
    korean.change()
    check(
      korean.sent.suffix(3) == ArraySlice(backspaceTap + [.text("하")]),
      "the join still works: \(korean.sent)")
  }

  /// Once typed text has left, an empty field still owes the Mac a real key
  /// edge; a Backspace inside kept text is UIKit's edit, read afterwards.
  private func backspaceOnEmptyFieldIsARealEdge() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 1), "")
    check(field.sent == backspaceTap, "an empty field still deletes on the Mac: \(field.sent)")
    field.edit(NSRange(location: 0, length: 0), "ab")
    field.change()
    field.edit(NSRange(location: 1, length: 1), "")
    field.change()
    check(field.sent.suffix(2) == ArraySlice(backspaceTap), "held text is deleted: \(field.sent)")
  }

  /// Return while the IME owns the composition is the IME's key: the Mac sees
  /// no key, and the committed composition leaves once through the change read.
  private func returnWhileMarkedIsTheImes() {
    let field = Field()
    field.text = "にほ"
    field.marked = NSRange(location: 0, length: 2)
    field.returnCallback()
    check(field.sent.isEmpty, "no key may reach the Mac while composing: \(field.sent)")
    field.change()
    check(field.sent == [.text("にほ")], "the commit leaves once: \(field.sent)")
  }

  /// A finished Return is a Mac key and ends the kept context, so a later
  /// replacement can never delete text from before it.
  private func returnEndsTheContext() {
    let field = Field()
    field.edit(NSRange(location: 0, length: 0), "ab")
    field.change()
    field.returnCallback()
    check(
      field.sent.suffix(2) == ArraySlice([.key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false)]),
      "Return leaves as a key pair: \(field.sent)")
    field.edit(NSRange(location: 0, length: 0), "x")
    field.change()
    check(field.sent.last == .text("x"), "the new text is sent whole: \(field.sent)")
    check(!field.sent.contains(.key(MirrorHID.backspace, true)), "no Backspace after Return")
  }

  /// The pacer takes text runs of at most 8 KiB and a key as a down/up pair in
  /// order: one long commit is cut, never sent as one over-bound event.
  private func longCommitIsCutForThePacer() {
    let field = Field()
    let long = String(repeating: "a", count: 9_000)
    field.edit(NSRange(location: 0, length: 0), long)
    field.change()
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
    typed.change()
    check(
      typed.sent == [
        .text("ab"), .key(MirrorHID.returnKey, true), .key(MirrorHID.returnKey, false),
        .text("cd"),
      ], "a key stays between its text, down before up: \(typed.sent)")
  }

  /// The UIKit glue is thin: inserts are accepted, the finished text is read
  /// from the change signal, and nothing is written to an empty field.
  private func bridgeGlueDrivesTheRule() {
    let bridge = source("ios/MirrorKeyboardBridge.swift")
    check(
      bridge.contains("field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)"),
      "the change signal must be wired")
    check(bridge.contains("MirrorKeyboardText.delivery("), "the change read must use the rule")
    check(bridge.contains("MirrorKeyboardText.edit("), "shouldChange must use the rule")
    check(bridge.contains("MirrorKeyboardText.returnKey("), "Return must use the rule")
    check(
      bridge.contains("if let text = plan.fieldText, field.text != text"),
      "a text is written only when it differs")
    check(
      bridge.contains("if let text = field.text, !text.isEmpty { field.text = \"\" }"),
      "an empty field is never assigned")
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
