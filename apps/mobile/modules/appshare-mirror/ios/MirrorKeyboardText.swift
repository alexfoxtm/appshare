import Foundation

/// The text half of the hidden keyboard field, without UIKit. UIKit owns the
/// field's text and marked range; this decides, for each delegate callback,
/// what may leave for the Mac and in which order.
///
/// The field only ever holds text the Mac has not seen: every delivery clears
/// it. Marked (IME) text is the IME's own and never leaves while it is marked;
/// the finished commit leaves once, and a key the input method used never
/// leaves as a key.
enum MirrorKeyboardText {
  /// What the bridge must do with one delegate callback.
  struct Plan {
    /// Let UIKit apply the edit (only marked text edits locally) or handle the
    /// key (Return while the IME composes).
    var acceptEdit = false
    /// Clear the field: the text is delivered or obsolete, so no later
    /// callback may replay it.
    var clearField = false
    /// What leaves for the Mac, in order, already cut into bounded events.
    var events: [MirrorInput] = []
  }

  /// `shouldChangeCharactersIn`: `fieldText` is the field's text before UIKit
  /// applies the edit and `marked` is whether an IME composition owns it.
  static func edit(
    fieldText: String, marked: Bool, range: NSRange, replacement: String
  ) -> Plan {
    if marked { return Plan(acceptEdit: true) }
    if fieldText.isEmpty {
      if replacement.isEmpty {
        guard range.length > 0 else { return Plan() }
        return Plan(clearField: true, events: backspace)
      }
      return Plan(clearField: true, events: MirrorCommittedText.events(replacement))
    }
    // Held text: UIKit inserted it while a composition owned the field (or
    // dictation did) and the Mac has not seen it. Edit it here and deliver the
    // result once; never deliver the old text after the edit.
    let text = fieldText as NSString
    let range = clamp(range, to: text.length)
    let result = text.replacingCharacters(in: range, with: replacement)
    guard !result.isEmpty else { return Plan(clearField: true) }
    return Plan(clearField: true, events: MirrorCommittedText.events(result))
  }

  /// `textFieldDidChangeSelection`: the field's text after UIKit's edit.
  static func selection(fieldText: String, marked: Bool) -> Plan {
    guard !marked, !fieldText.isEmpty else { return Plan() }
    return Plan(clearField: true, events: MirrorCommittedText.events(fieldText))
  }

  /// `textFieldShouldReturn`: held text leaves before the Return edge. While a
  /// composition owns the field the IME owns Return too: UIKit handles it and
  /// the commit leaves once through `selection`, never as a Mac key.
  static func returnKey(fieldText: String, marked: Bool) -> Plan {
    if marked { return Plan(acceptEdit: true) }
    var plan = selection(fieldText: fieldText, marked: false)
    plan.events += [returnDown, returnUp]
    return plan
  }

  private static var backspace: [MirrorInput] {
    [
      .key(hidUsage: MirrorHID.backspace, down: true, modifiers: 0),
      .key(hidUsage: MirrorHID.backspace, down: false, modifiers: 0),
    ]
  }

  private static var returnDown: MirrorInput {
    .key(hidUsage: MirrorHID.returnKey, down: true, modifiers: 0)
  }

  private static var returnUp: MirrorInput {
    .key(hidUsage: MirrorHID.returnKey, down: false, modifiers: 0)
  }

  /// UIKit ranges address the field's current text, but a range is clamped
  /// anyway: an out-of-bounds range would trap inside `replacingCharacters`.
  private static func clamp(_ range: NSRange, to length: Int) -> NSRange {
    guard range.location != NSNotFound else { return NSRange(location: length, length: 0) }
    let start = min(max(0, range.location), length)
    let end = range.length >= length - start ? length : start + range.length
    return NSRange(location: start, length: end - start)
  }
}
