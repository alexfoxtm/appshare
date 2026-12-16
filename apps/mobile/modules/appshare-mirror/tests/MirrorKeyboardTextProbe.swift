import Foundation

// Offline probe for the hidden keyboard field's text rule in
// MirrorKeyboardText.swift, driven through a model of the UITextField callbacks
// the bridge sees. It proves three properties without a device, simulator or
// network:
// - marked (IME) text never leaves while it is marked;
// - committed text leaves exactly once and in callback order, including when
//   UIKit unmarks the composition before the delegate is asked (the case that
//   used to replay a stale composition after its own commit);
// - one callback is one delivery: nothing is batched or debounced.
// The UIKit glue itself cannot build offline, so the last section audits its
// source instead: no timer or queue in the delivery path, and the marked-text
// guards the model assumes.
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorControlConsent.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorTransport.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPicturePolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorKeyboardText.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorKeyboardTextProbe.swift \
//     -o /tmp/MirrorKeyboardTextProbe && /tmp/MirrorKeyboardTextProbe

/// One mirror editor's hidden field: the text and marked state UIKit owns, and
/// what the Mac received. The bridge's delegate work is driven by the
/// production rule; the field model is the probe's documented assumption.
private final class FieldModel {
  private(set) var text = ""
  private(set) var marked = false
  /// What the Mac has received, with Backspace applied as the Mac would.
  private(set) var mac = ""
  /// One entry per callback: the events it delivered, rendered for comparison.
  private(set) var callbacks: [[String]] = []

  /// UIKit starts a marked composition.
  func mark(_ markedText: String) {
    text = markedText
    marked = true
  }

  /// The IME ends marking without an edit (unmarkText).
  func unmark() {
    marked = false
  }

  /// UITextFieldDelegate.shouldChangeCharactersIn.
  func shouldChange(range: NSRange, replacement: String) {
    let delivery = MirrorKeyboardText.shouldChange(
      fieldText: text, marked: marked, range: range, replacement: replacement)
    if marked {
      precondition(delivery.events.isEmpty, "marked text must never leave: \(delivery)")
    }
    callbacks.append(render(delivery.events))
    deliver(delivery.events)
    if delivery.edit == .keepLocal {
      text = (text as NSString).replacingCharacters(in: range, with: replacement)
    } else {
      text = ""
    }
  }

  /// UITextFieldDelegate.textFieldDidChangeSelection.
  func selectionChanged() {
    let events = MirrorKeyboardText.selection(fieldText: text, marked: marked)
    if marked {
      precondition(events.isEmpty, "marked text must never leave: \(events)")
    }
    callbacks.append(render(events))
    deliver(events)
    if !events.isEmpty { text = "" }
  }

  /// Every event of one callback, in order, against the Mac's text.
  private func deliver(_ events: [MirrorInput]) {
    for event in events {
      switch event {
      case let .text(value):
        mac += value
      case let .key(usage, down, _):
        if usage == MirrorHID.backspace, !down, !mac.isEmpty { mac.removeLast() }
      case .pointer, .scroll:
        preconditionFailure("the keyboard never sends pointer or scroll")
      }
    }
  }

  private func render(_ events: [MirrorInput]) -> [String] {
    events.map { event in
      switch event {
      case let .text(value): return "text(\(value))"
      case let .key(usage, down, modifiers):
        return "key(\(usage),\(down ? "down" : "up"),\(modifiers))"
      case let .pointer(action, x, y): return "pointer(\(action),\(x),\(y))"
      case let .scroll(x, y, dx, dy): return "scroll(\(x),\(y),\(dx),\(dy))"
      }
    }
  }
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func run() throws {
    asciiTypingIsImmediateAndOrdered()
    markedCompositionNeverLeaves()
    commitWithMarkedStillSetLeavesOnce()
    unmarkFirstCommitLeavesOnce()
    unmarkFirstTrailingBackspaceKeepsOrder()
    unmarkFirstMidDeletionLeavesResult()
    selectAllDeletionSendsNothing()
    emptyDeletionLeavesTextWithoutAKey()
    repeatedCharactersAreNotDeduplicated()
    commitThenTypingKeepsOrder()
    replacementOfUnmarkedFieldTextIsOneEdit()
    insertionAfterUnmarkedFieldTextIsOneEdit()
    emptyFieldBackspaceIsAKeyPair()
    markedSelectionLeavesNothing()
    oneHundredKeysAreOneHundredDeliveries()
    try sourceAudit()
    print("MIRROR KEYBOARD TEXT PROBE: \(checks) assertions passed")
  }

  /// Plain typing: each callback delivers its own character, in order.
  private func asciiTypingIsImmediateAndOrdered() {
    let field = FieldModel()
    for character in "ab" {
      field.shouldChange(range: NSRange(location: 0, length: 0), replacement: String(character))
    }
    check(field.callbacks == [["text(a)"], ["text(b)"]], "one delivery per key: \(field.callbacks)")
    check(field.mac == "ab")
    check(field.text.isEmpty, "the field is cleared after each delivery")
  }

  /// A marked composition is UIKit's: no callback may deliver it.
  private func markedCompositionNeverLeaves() {
    let field = FieldModel()
    field.mark("に")
    field.shouldChange(range: NSRange(location: 0, length: 1), replacement: "にほ")
    field.selectionChanged()
    check(field.callbacks == [[], []], "nothing leaves while marked: \(field.callbacks)")
    check(field.mac.isEmpty)
    check(field.text == "にほ", "UIKit keeps the composition: \(field.text)")
  }

  /// Commit while the field still reports marked text: UIKit applies the
  /// edit, then the selection callback delivers the committed text once.
  private func commitWithMarkedStillSetLeavesOnce() {
    let field = FieldModel()
    field.mark("にほ")
    field.shouldChange(range: NSRange(location: 0, length: 2), replacement: "日本")
    field.unmark()
    field.selectionChanged()
    check(field.mac == "日本", "the commit leaves once: \(field.mac)")
    check(field.text.isEmpty)
  }

  /// Some IMEs unmark before the delegate sees the commit. The replacement is
  /// the authoritative text: the unmarked composition must not be replayed
  /// after it by the selection callback.
  private func unmarkFirstCommitLeavesOnce() {
    let field = FieldModel()
    field.mark("にほ")
    field.unmark()
    field.shouldChange(range: NSRange(location: 0, length: 2), replacement: "日本")
    field.selectionChanged()
    check(field.mac == "日本", "no replay of the composition: \(field.mac)")
    check(field.text.isEmpty, "the refused edit consumed the field text")
  }

  /// A trailing Backspace on unmarked composition text delivers the resulting
  /// text once: the Mac never saw the composition, so there is nothing to
  /// delete there.
  private func unmarkFirstTrailingBackspaceKeepsOrder() {
    let field = FieldModel()
    field.mark("にほ")
    field.unmark()
    field.shouldChange(range: NSRange(location: 1, length: 1), replacement: "")
    check(field.callbacks == [["text(に)"]], "the result, not a key: \(field.callbacks)")
    check(field.mac == "に")
  }

  /// Deleting all unmarked composition text sends nothing: the Mac never had
  /// it, and a Backspace would delete a unit the Mac does have.
  private func selectAllDeletionSendsNothing() {
    let field = FieldModel()
    field.mark("にほ")
    field.unmark()
    field.shouldChange(range: NSRange(location: 0, length: 2), replacement: "")
    check(field.callbacks == [[]], "nothing to deliver: \(field.callbacks)")
    check(field.mac.isEmpty)
    check(field.text.isEmpty, "the consumed field text is cleared")
  }

  /// A deletion inside unmarked composition text delivers the resulting text,
  /// not the old text plus a key that would delete the wrong unit.
  private func unmarkFirstMidDeletionLeavesResult() {
    let field = FieldModel()
    field.mark("にほん")
    field.unmark()
    field.shouldChange(range: NSRange(location: 1, length: 1), replacement: "")
    check(field.callbacks == [["text(にん)"]], "the edit result is delivered: \(field.callbacks)")
    check(field.mac == "にん")
  }

  /// A deletion with an empty range removes nothing: deliver the text alone,
  /// never a Backspace that would delete a unit the user did not select.
  private func emptyDeletionLeavesTextWithoutAKey() {
    let field = FieldModel()
    field.mark("ab")
    field.unmark()
    field.shouldChange(range: NSRange(location: 2, length: 0), replacement: "")
    check(field.callbacks == [["text(ab)"]], "no key for an empty deletion: \(field.callbacks)")
    check(field.mac == "ab")
  }

  /// Exactly-once must not become at-most-once: the same character typed
  /// twice is two deliveries.
  private func repeatedCharactersAreNotDeduplicated() {
    let field = FieldModel()
    for _ in 0..<2 {
      field.shouldChange(range: NSRange(location: 0, length: 0), replacement: "a")
    }
    check(field.mac == "aa", "both keys leave: \(field.mac)")
  }

  /// A commit followed by typing keeps the user's order.
  private func commitThenTypingKeepsOrder() {
    let field = FieldModel()
    field.mark("にほ")
    field.shouldChange(range: NSRange(location: 0, length: 2), replacement: "日本")
    field.unmark()
    field.selectionChanged()
    field.shouldChange(range: NSRange(location: 0, length: 0), replacement: "a")
    check(field.mac == "日本a", "commit before the next key: \(field.mac)")
  }

  /// Unmarked text left in the field is older than the edit: the edit's
  /// result is delivered once, never the old text followed by the replacement.
  private func replacementOfUnmarkedFieldTextIsOneEdit() {
    let field = FieldModel()
    field.mark("ab")
    field.unmark()
    field.shouldChange(range: NSRange(location: 0, length: 2), replacement: "x")
    check(field.callbacks == [["text(x)"]], "one resulting text: \(field.callbacks)")
    check(field.mac == "x")
  }

  private func insertionAfterUnmarkedFieldTextIsOneEdit() {
    let field = FieldModel()
    field.mark("ab")
    field.unmark()
    field.shouldChange(range: NSRange(location: 2, length: 0), replacement: "c")
    check(field.callbacks == [["text(abc)"]], "one resulting text: \(field.callbacks)")
    check(field.mac == "abc")
  }

  /// With nothing in the field a deletion is a real Backspace key pair, the
  /// only key the text delegate itself produces.
  private func emptyFieldBackspaceIsAKeyPair() {
    let field = FieldModel()
    field.shouldChange(range: NSRange(location: 0, length: 1), replacement: "")
    check(
      field.callbacks == [["key(42,down,0)", "key(42,up,0)"]],
      "down then up: \(field.callbacks)")
  }

  private func markedSelectionLeavesNothing() {
    check(MirrorKeyboardText.selection(fieldText: "abc", marked: true).isEmpty)
    check(!MirrorKeyboardText.selection(fieldText: "abc", marked: false).isEmpty)
  }

  /// No batching: a hundred callbacks are a hundred deliveries of one event,
  /// and none waits for a timer.
  private func oneHundredKeysAreOneHundredDeliveries() {
    let field = FieldModel()
    for _ in 0..<100 {
      field.shouldChange(range: NSRange(location: 0, length: 0), replacement: "x")
    }
    check(field.callbacks.count == 100)
    check(field.callbacks.allSatisfy { $0 == ["text(x)"] }, "each callback delivers its own key")
    check(field.mac.count == 100)
  }

  // MARK: - The UIKit glue (source audit)

  /// The bridge and the view's send path cannot build offline, so their exact
  /// wiring is audited: the delivery path holds no timer, queue or debounce,
  /// and the marked-text guards the model above assumes are present.
  private func sourceAudit() throws {
    let bridge = try source("ios/MirrorKeyboardBridge.swift")
    let lowered = bridge.lowercased()
    for forbidden in ["timer", "asyncafter", "dispatchqueue", "debounce"] {
      check(!lowered.contains(forbidden), "the keyboard path has no \(forbidden)")
    }
    check(
      bridge.components(separatedBy: "markedTextRange").count - 1 >= 4,
      "every marked-text entry point is guarded")
    check(bridge.contains("self?.send("), "the key handler sends synchronously")
    check(bridge.contains("isDiscarding = true"), "a discard gates every late callback")

    let view = try source("ios/AppShareMirrorView.swift")
    let send = memberBody(view, "private func sendKeyboard(_ events: [MirrorInput], generation: UInt64) {")
    check(
      send.contains("for event in events { stroke.send(event) }"),
      "the keyboard sends each event in order, nothing coalesced: \(send)")
    for forbidden in ["Timer", "asyncAfter", "DispatchQueue", "Task"] {
      check(!send.contains(forbidden), "the keyboard send path has no \(forbidden)")
    }

    // The wire turn is a serial chain, so the order the bridge sends is the
    // order the Mac receives, and only pointer moves are ever coalesced.
    let session = try source("ios/MirrorSession.swift")
    check(session.contains("await previous?.value"), "each control write waits for the one before it")
    check(
      session.contains("if let pointer, pointer.action == \"move\""),
      "only adjacent pointer moves are coalesced, never keys or text")
  }

  private func source(_ relative: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(relative)
    return try String(contentsOf: url, encoding: .utf8)
  }

  private func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing member: \(signature)")
    }
    let rest = source[start.upperBound...]
    guard let end = rest.range(of: "\n  }") else { return String(rest) }
    return String(rest[..<end.lowerBound])
  }
}

@main
struct MirrorKeyboardTextProbe {
  static func main() throws {
    try Probe().run()
  }
}
