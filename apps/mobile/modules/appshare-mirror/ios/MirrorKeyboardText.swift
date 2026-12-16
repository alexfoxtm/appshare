import Foundation

/// The text half of the hidden keyboard field, without UIKit. UIKit owns the
/// field's text and marked range; this decides, for each delegate callback,
/// what may leave and in which order.
///
/// - Marked (IME) text never leaves while it is marked: UIKit edits it locally.
/// - A refused edit first accounts for whatever unmarked text the field still
///   holds. That text is older than the edit and has never left, so it is
///   delivered in order and the field is cleared; a commit can never replay a
///   stale composition later.
/// - One callback returns one text delivery at most: repeated characters are
///   never deduplicated across callbacks.
enum MirrorKeyboardText {
  /// What the bridge must do with one edit callback.
  enum Edit: Equatable {
    /// UIKit edits the marked text locally.
    case keepLocal
    /// Refuse the edit, deliver `events` in order and clear the field.
    case refuse
  }

  struct Delivery {
    let edit: Edit
    let events: [MirrorInput]
  }

  /// `shouldChangeCharactersIn`: `fieldText` is the hidden field's text before
  /// UIKit applies the edit.
  static func shouldChange(
    fieldText: String, marked: Bool, range: NSRange, replacement: String
  ) -> Delivery {
    if marked {
      return Delivery(edit: .keepLocal, events: [])
    }
    if fieldText.isEmpty {
      if replacement.isEmpty {
        guard range.length > 0 else { return Delivery(edit: .refuse, events: []) }
        return Delivery(edit: .refuse, events: backspace)
      }
      return Delivery(edit: .refuse, events: [.text(replacement)])
    }
    // Unmarked text still in the field is a composition UIKit has already
    // unmarked. It was never delivered, so this edit's result is delivered
    // once, with the replacement applied to it instead of replayed after it.
    // A result that is empty needs no event: the Mac never saw that text.
    let result = (fieldText as NSString).replacingCharacters(in: range, with: replacement)
    guard !result.isEmpty else { return Delivery(edit: .refuse, events: []) }
    return Delivery(edit: .refuse, events: [.text(result)])
  }

  /// `textFieldDidChangeSelection`: the field's text after UIKit's edit.
  static func selection(fieldText: String, marked: Bool) -> [MirrorInput] {
    guard !marked, !fieldText.isEmpty else { return [] }
    return [.text(fieldText)]
  }

  private static var backspace: [MirrorInput] {
    [
      .key(hidUsage: MirrorHID.backspace, down: true, modifiers: 0),
      .key(hidUsage: MirrorHID.backspace, down: false, modifiers: 0),
    ]
  }
}
