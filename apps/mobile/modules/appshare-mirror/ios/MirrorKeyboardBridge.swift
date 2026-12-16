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
  private var isDiscarding = false
  /// The responder ended without this bridge asking (system dismissal or
  /// focus loss). Never fired while discarding on purpose.
  var onResign: (() -> Void)?

  init(host: UIView, send: @escaping ([MirrorInput]) -> Void) {
    self.host = host
    self.send = send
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
    field.keyHandler = { [weak self] usage, modifiers, down in
      self?.send([.key(hidUsage: usage, down: down, modifiers: modifiers)])
    }
    host.addSubview(field)
  }

  /// True only when the hidden field really owns the keyboard.
  @discardableResult
  func show() -> Bool {
    guard let host, field.superview === host, host.window != nil else { return false }
    return field.becomeFirstResponder()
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
    field.text = ""
    _ = field.resignFirstResponder()
    field.removeFromSuperview()
    isDiscarding = false
  }

  func textField(
    _ textField: UITextField, shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    guard !isDiscarding else { return false }
    let delivery = MirrorKeyboardText.shouldChange(
      fieldText: textField.text ?? "", marked: textField.markedTextRange != nil,
      range: range, replacement: string)
    guard delivery.edit == .refuse else { return true }
    // The refused edit's text is delivered now, so the field must not keep a
    // copy a later selection callback could replay out of order.
    textField.text = ""
    send(delivery.events)
    return false
  }

  func textFieldDidChangeSelection(_ textField: UITextField) {
    guard !isDiscarding else { return }
    let events = MirrorKeyboardText.selection(
      fieldText: textField.text ?? "", marked: textField.markedTextRange != nil)
    guard !events.isEmpty else { return }
    textField.text = ""
    send(events)
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard !isDiscarding else { return false }
    // A Return left to the bridge while the IME still owns marked text must
    // never reach the Mac ahead of that text: deliver the composition first,
    // then the key, in the user's order.
    if textField.markedTextRange != nil {
      let events = MirrorKeyboardText.selection(fieldText: textField.text ?? "", marked: false)
      textField.text = ""
      send(events)
    }
    send([
      .key(hidUsage: MirrorHID.returnKey, down: true, modifiers: 0),
      .key(hidUsage: MirrorHID.returnKey, down: false, modifiers: 0),
    ])
    return false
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
    let ordered = Array(presses)
    let (ups, forward) = partition.cancelled(ordered.map(describe))
    for up in ups {
      keyHandler?(up.usage, up.modifiers, false)
    }
    if !forward.isEmpty {
      super.pressesCancelled(Set(forward.map { ordered[$0] }), with: event)
    }
  }

  /// Describes one press without UIKit types leaking into the partition rule:
  /// nil usage is an ordinary key UIKit must keep. A nil `key` (a press with
  /// no key at all) is ordinary too, so it is forwarded, never swallowed.
  private func describe(_ press: UIPress) -> MirrorHardwarePress {
    guard let key = press.key, let usage = MirrorHID.usage(key.keyCode) else {
      return MirrorHardwarePress(usage: nil, modifiers: 0)
    }
    return MirrorHardwarePress(usage: usage, modifiers: MirrorHID.modifiers(key.modifierFlags))
  }
}

extension MirrorHID {
  static func usage(_ code: UIKeyboardHIDUsage) -> UInt32? {
    switch code {
    case .keyboardReturnOrEnter: return returnKey
    case .keyboardEscape: return escape
    case .keyboardDeleteOrBackspace: return backspace
    case .keyboardTab: return tab
    case .keyboardDeleteForward: return forwardDelete
    case .keyboardRightArrow: return rightArrow
    case .keyboardLeftArrow: return leftArrow
    case .keyboardDownArrow: return downArrow
    case .keyboardUpArrow: return upArrow
    default: return nil
    }
  }

  static func modifiers(_ flags: UIKeyModifierFlags) -> UInt32 {
    var bits: UInt32 = 0
    if flags.contains(.shift) { bits |= shift }
    if flags.contains(.control) { bits |= control }
    if flags.contains(.alternate) { bits |= option }
    if flags.contains(.command) { bits |= command }
    return bits
  }
}
