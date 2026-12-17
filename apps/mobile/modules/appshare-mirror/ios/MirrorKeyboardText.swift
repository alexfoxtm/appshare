import Foundation

/// The text half of the hidden keyboard field, without UIKit. UIKit owns the
/// field's text and marked range; this decides, for each delegate callback,
/// what may leave for the Mac and in which order.
///
/// UIKit asks the delegate before it marks text, so an insert is never
/// refused: refusing it would stop a composition before it starts. The
/// finished text is read after UIKit applies the change, from the field itself.
///
/// The field keeps the last delivered text as context. The Mac's caret is right
/// after it, so a change that replaces part of it can be repaired with the
/// fewest Backspaces (the Mac deletes a grapheme per tap) followed by the new
/// text, instead of sending the replacement text on top of the old one. That
/// context is dropped whenever something else may have moved the Mac's caret.
enum MirrorKeyboardText {
  /// Longest delivered context kept in the field. Hangul builds a syllable by
  /// replacing the last character without marked text, so a context ending in
  /// one is never cut.
  static let maxContext = 64

  /// What `shouldChangeCharactersIn` decides.
  struct Edit {
    /// Let UIKit apply the change.
    var accept = true
    /// What leaves for the Mac, in order.
    var events: [MirrorInput] = []
  }

  /// What a post-change read of the field decides.
  struct Delivery {
    /// The field text to write, or nil to leave what UIKit made.
    var fieldText: String?
    /// The delivered context the next change is diffed against.
    var tail: String
    /// What leaves for the Mac, in order.
    var events: [MirrorInput] = []
  }

  /// `shouldChangeCharactersIn`: UIKit asks before it marks text, so every
  /// insert or in-field edit is accepted and read afterwards. Only a Backspace
  /// with nothing in the field is acted on here, because UIKit then calls no
  /// change callback and the Mac still owes the key edge.
  static func edit(
    fieldText: String, marked: Bool, range: NSRange, replacement: String
  ) -> Edit {
    guard !marked, fieldText.isEmpty, replacement.isEmpty, range.length > 0 else {
      return Edit()
    }
    return Edit(accept: false, events: backspace)
  }

  /// A post-change read of the field (`.editingChanged` or the selection
  /// callback): not marked and changed since the last delivery means the
  /// difference is finished text, sent once.
  static func delivery(fieldText: String, marked: Bool, tail: String) -> Delivery {
    // Marked text is the IME's own: nothing leaves while it owns the field.
    guard !marked else { return Delivery(fieldText: nil, tail: tail) }
    if fieldText == tail { return Delivery(fieldText: nil, tail: tail) }
    if fieldText.hasPrefix(tail) {
      let added = String(fieldText.dropFirst(tail.count))
      var plan = Delivery(
        fieldText: nil, tail: fieldText, events: MirrorCommittedText.events(added))
      if fieldText.count > maxContext, !endsInHangul(fieldText) {
        plan.fieldText = ""
        plan.tail = ""
      }
      return plan
    }
    // UIKit replaced part (or all) of the delivered context. The Mac's caret is
    // right after it, so deleting the changed graphemes and retyping what
    // follows the common prefix leaves exactly the field's text.
    let common = commonPrefix(fieldText, tail)
    var events: [MirrorInput] = []
    for _ in 0..<(tail.count - common) { events += backspace }
    events += MirrorCommittedText.events(String(fieldText.dropFirst(common)))
    return Delivery(fieldText: nil, tail: fieldText, events: events)
  }

  /// `textFieldShouldReturn`: while the IME composes it owns Return, and
  /// letting UIKit have it commits the composition through `delivery`. With
  /// nothing composing, Return is a Mac key.
  static func returnKey(marked: Bool) -> Edit {
    if marked { return Edit() }
    return Edit(accept: false, events: [returnDown, returnUp])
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

  /// Whether the text ends inside a Hangul composition, which the Korean
  /// keyboard builds by replacing the last character without marked text.
  private static func endsInHangul(_ text: String) -> Bool {
    guard let last = text.unicodeScalars.last else { return false }
    return (0x1100...0x11FF).contains(last.value)      // Jamo
      || (0x3130...0x318F).contains(last.value)         // Compatibility Jamo
      || (0xA960...0xA97F).contains(last.value)         // Jamo Extended-A
      || (0xAC00...0xD7A3).contains(last.value)         // Syllables
      || (0xD7B0...0xD7FF).contains(last.value)         // Jamo Extended-B
  }

  /// The number of leading graphemes the two texts share.
  private static func commonPrefix(_ first: String, _ second: String) -> Int {
    var shared = 0
    for (left, right) in zip(first, second) {
      guard left == right else { break }
      shared += 1
    }
    return shared
  }
}
