import UIKit

/// Native keyboard for one approved control grant. A hidden text field owns
/// the system keyboard and IME; committed text and key presses leave only
/// through `send`, which the view binds to the current control lease. Marked
/// text stays local and is discarded on hide or revoke. Suggestions,
/// autocorrection and clipboard actions are off, and nothing typed is logged.
@MainActor
final class MirrorKeyboardBridge: NSObject, UITextFieldDelegate {
  private let field = MirrorKeyboardField()
  private weak var host: UIView?
  private let send: ([MirrorInput]) -> Void
  private let sendCommitted: ([MirrorInput]) -> Void
  private var isDiscarding = false
  /// Text already delivered that the field still holds as context, so a later
  /// change that replaces it is repaired instead of arriving twice.
  private var sentTail = ""
  /// The responder ended without this bridge asking (system dismissal or
  /// focus loss). Never fired while discarding on purpose.
  var onResign: (() -> Void)?
  /// One short line for committed text this bridge cannot send.
  var onNotice: ((String) -> Void)?

  /// Every hardware press the field meets, sent or not.
  var onPresses: ((Set<UIPress>, MirrorPressPhase) -> Void)? {
    didSet { field.pressesHandler = onPresses }
  }

  init(
    host: UIView, send: @escaping ([MirrorInput]) -> Void,
    sendCommitted: @escaping ([MirrorInput]) -> Void
  ) {
    self.host = host
    self.send = send
    self.sendCommitted = sendCommitted
    super.init()
    field.delegate = self
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.smartQuotesType = .no
    field.smartDashesType = .no
    field.smartInsertDeleteType = .no
    field.autocapitalizationType = .none
    field.keyboardType = .default
    field.returnKeyType = .default
    field.textContentType = nil
    field.isAccessibilityElement = false
    field.accessibilityElementsHidden = true
    field.backgroundColor = .clear
    field.tintColor = .clear
    field.textColor = .clear
    field.alpha = 0.01
    field.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
    field.keyHandler = { [weak self] usage, modifiers, down in
      guard let self else { return }
      // A key sent to the Mac may move its caret or edit its text: the kept
      // context ends here, so no later Backspace is sent for it.
      self.forgetTail()
      // A press joins the paced queue behind committed text; its release
      // goes at once, balancing a key that may already be on the wire.
      if down {
        self.sendCommitted([.key(hidUsage: usage, down: true, modifiers: modifiers)])
      } else {
        self.send([.key(hidUsage: usage, down: false, modifiers: modifiers)])
      }
    }
    host.addSubview(field)
  }

  /// True only when the hidden field really owns the keyboard.
  @discardableResult
  func show() -> Bool {
    guard let host, field.superview === host, host.window != nil else { return false }
    return field.becomeFirstResponder()
  }

  /// The Mac's caret is no longer right after the delivered context (a pointer
  /// press, a Mac key, a focus or grant change), so it may not be deleted from.
  /// Only a nonempty field is written: assigning text resets UIKit's input
  /// context.
  func forgetTail() {
    sentTail = ""
    if let text = field.text, !text.isEmpty { field.text = "" }
  }

  /// Balance every key still held, without touching the composition: the
  /// caller retires the session generation between this and `discard`.
  func releaseHeldKeys() {
    field.releaseHeldKeys()
  }

  /// Balance every key still held under this bridge's authority, then drop
  /// the composition and the local buffer. The ups leave through `send`
  /// while the keyboard lifetime that carried the downs is still current.
  func discard() {
    isDiscarding = true
    field.releaseHeldKeys()
    forgetTail()
    _ = field.resignFirstResponder()
    field.removeFromSuperview()
    isDiscarding = false
  }

  /// `.editingChanged`: UIKit applied a text change; read what is finished.
  @objc private func editingChanged() {
    deliverChange()
  }

  /// Reads the field after a change. Not marked and changed since the last
  /// delivery means the difference is finished text: sent once. Plain typing
  /// keeps the field as context but writes nothing back to it.
  private func deliverChange() {
    guard !isDiscarding else { return }
    let fieldText = field.text ?? ""
    let marked = field.markedTextRange != nil
    // A commit over the phone's own event bound cannot travel at all; say so
    // instead of dropping the paste in silence. Anything under it is cut at
    // the Mac's bound by MirrorCommittedText, not dropped.
    if !marked, fieldText.hasPrefix(sentTail),
      fieldText.dropFirst(sentTail.count).utf8.count > MirrorCommittedText.maxEventBytes
    {
      onNotice?("That paste is too long to send.")
    }
    let plan = MirrorKeyboardText.delivery(fieldText: fieldText, marked: marked, tail: sentTail)
    sentTail = plan.tail
    if let text = plan.fieldText, field.text != text { field.text = text }
    sendCommitted(plan.events)
  }

  func textField(
    _ textField: UITextField, shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    guard !isDiscarding else { return false }
    let plan = MirrorKeyboardText.edit(
      fieldText: textField.text ?? "", marked: textField.markedTextRange != nil,
      range: range, replacement: string)
    sendCommitted(plan.events)
    return plan.accept
  }

  func textFieldDidChangeSelection(_ textField: UITextField) {
    deliverChange()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard !isDiscarding else { return false }
    let plan = MirrorKeyboardText.returnKey(marked: textField.markedTextRange != nil)
    if !plan.accept { forgetTail() }
    sendCommitted(plan.events)
    return plan.accept
  }

  /// The responder ended for a reason other than `discard()`: the system
  /// dismissed the keyboard or another control took focus. Report it so the
  /// published keyboard status can turn false immediately.
  func textFieldDidEndEditing(_ textField: UITextField) {
    guard !isDiscarding else { return }
    onResign?()
  }
}

/// The responder that receives hardware keys. It keeps UIKit's text editing
/// for ordinary characters (so the IME composes normally) but owns the special
/// keys this contract sends as HID pairs, and refuses every clipboard action.
final class MirrorKeyboardField: UITextField {
  var keyHandler: ((UInt32, UInt32, Bool) -> Void)?
  var pressesHandler: ((Set<UIPress>, MirrorPressPhase) -> Void)?
  private var partition = MirrorKeyboardPressPartition()

  override var canBecomeFirstResponder: Bool { true }

  /// One up per held down, carrying the modifiers its down carried. Called
  /// before the keyboard lifetime is retired, so the balance uses the same
  /// authority as the downs.
  func releaseHeldKeys() {
    for up in partition.releaseHeldKeys() {
      keyHandler?(up.usage, up.modifiers, false)
    }
  }

  // An empty field still owes the Mac a real Backspace key pair; UIKit does
  // not call the delegate when there is nothing to delete.
  override func deleteBackward() {
    if (text ?? "").isEmpty, markedTextRange == nil {
      keyHandler?(MirrorHID.backspace, 0, true)
      keyHandler?(MirrorHID.backspace, 0, false)
      return
    }
    super.deleteBackward()
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(paste(_:)) || action == #selector(copy(_:))
      || action == #selector(cut(_:)) || action == #selector(select(_:))
      || action == #selector(selectAll(_:))
    {
      return false
    }
    return super.canPerformAction(action, withSender: sender)
  }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    pressesHandler?(presses, .began)
    let ordered = Array(presses)
    let (downs, forward) = partition.began(
      ordered.map(describe), marked: markedTextRange != nil)
    for down in downs {
      keyHandler?(down.usage, down.modifiers, true)
    }
    if !forward.isEmpty {
      super.pressesBegan(Set(forward.map { ordered[$0] }), with: event)
    }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    pressesHandler?(presses, .ended)
    let ordered = Array(presses)
    let (ups, forward) = partition.ended(ordered.map(describe))
    for up in ups {
      keyHandler?(up.usage, up.modifiers, false)
    }
    if !forward.isEmpty {
      super.pressesEnded(Set(forward.map { ordered[$0] }), with: event)
    }
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    pressesHandler?(presses, .cancelled)
    let ordered = Array(presses)
    let (ups, forward) = partition.cancelled(ordered.map(describe))
    for up in ups {
      keyHandler?(up.usage, up.modifiers, false)
    }
    if !forward.isEmpty {
      super.pressesCancelled(Set(forward.map { ordered[$0] }), with: event)
    }
  }

  /// Describes one press without UIKit types leaking into the partition rule.
  /// A nil `key` (a press with no key at all) has raw usage 0 and is ordinary,
  /// so it is forwarded, never swallowed.
  private func describe(_ press: UIPress) -> MirrorHardwarePress {
    guard let key = press.key else { return MirrorHardwarePress(rawUsage: 0, modifiers: 0) }
    // UIKeyboardHIDUsage is CFIndex-backed; every value is a USB HID usage.
    let rawUsage = UInt16(truncatingIfNeeded: key.keyCode.rawValue)
    return MirrorHardwarePress(
      rawUsage: rawUsage,
      modifiers: MirrorHID.modifiers(key.modifierFlags),
      isModifier: MirrorHardwareKeys.isModifierKey(rawUsage))
  }
}

extension MirrorHID {
  static func modifiers(_ flags: UIKeyModifierFlags) -> UInt32 {
    var bits: UInt32 = 0
    if flags.contains(.shift) { bits |= shift }
    if flags.contains(.control) { bits |= control }
    if flags.contains(.alternate) { bits |= option }
    if flags.contains(.command) { bits |= command }
    return bits
  }
}
