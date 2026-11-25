import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// The text owned by one Mac field grant. Keep its identity in StreamClient.
struct InlineFieldDraft {
    private(set) var revision: UInt64
    private(set) var inFlight: InlineFieldEdit?
    private var accepted = ""
    private var desired: String?
    private var pendingBackspaces = 0
    private var pendingSubmit = false
    var backspaceEnabled: Bool {
        didSet {
            if !backspaceEnabled { pendingBackspaces = 0 }
        }
    }
    var submitEnabled: Bool {
        didSet {
            if !submitEnabled { pendingSubmit = false }
        }
    }

    init(revision: UInt64, backspaceEnabled: Bool = false, submitEnabled: Bool = false) {
        self.revision = revision
        self.backspaceEnabled = backspaceEnabled
        self.submitEnabled = submitEnabled
    }

    var hasChanges: Bool {
        inFlight != nil || pendingBackspaces > 0 || pendingSubmit ||
            desired.map { !$0.utf8.elementsEqual(accepted.utf8) } == true
    }

    mutating func stage(_ text: String?, deletingBeforeSegment: Bool = false, submitting: Bool = false) {
        desired = text
        if text == nil {
            pendingBackspaces = 0
            pendingSubmit = false
        } else {
            if deletingBeforeSegment, backspaceEnabled { pendingBackspaces += 1 }
            if submitting, submitEnabled { pendingSubmit = true }
        }
    }

    mutating func nextEdit(token: String) -> InlineFieldEdit? {
        guard inFlight == nil, revision < UInt64.max,
              let desired, pendingBackspaces > 0 || pendingSubmit || !desired.utf8.elementsEqual(accepted.utf8) else { return nil }
        let count = min(pendingBackspaces, InlineFieldEdit.maxBackspace)
        let shouldSubmit = pendingSubmit && pendingBackspaces - count == 0
        let edit = InlineFieldEdit(token: token, revision: revision, text: desired,
                                   backspace: count > 0 ? count : nil,
                                   submit: shouldSubmit ? true : nil)
        pendingBackspaces -= count
        if shouldSubmit { pendingSubmit = false }
        inFlight = edit
        return edit
    }

    mutating func apply(_ reply: InlineFieldEditReply) -> InlineFieldEditReply.Outcome? {
        guard let edit = inFlight, reply.token == edit.token else { return nil }
        switch reply.outcome {
        case .applied:
            guard edit.revision < UInt64.max, reply.revision == edit.revision + 1 else { return nil }
            revision = reply.revision
            accepted = edit.text
        case .refused, .unknown:
            guard reply.revision == edit.revision else { return nil }
            stage(nil)
        }
        inFlight = nil
        return reply.outcome
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

struct ScopedFieldKeyboardInput: UIViewRepresentable {
    let secure: Bool
    let send: (InputEvent) -> Void
    let dismissed: () -> Void

    func makeUIView(context: Context) -> Responder {
        let view = Responder()
        view.isSecureTextEntry = secure
        view.send = send
        view.dismissed = dismissed
        return view
    }

    func updateUIView(_ view: Responder, context: Context) {
        view.send = send
        view.dismissed = dismissed
    }

    static func dismantleUIView(_ view: Responder, coordinator: ()) {
        view.send = nil
        view.dismissed = nil
        _ = view.resignFirstResponder()
    }

    final class Responder: UIView, UIKeyInput {
        var send: ((InputEvent) -> Void)?
        var dismissed: (() -> Void)?
        override var canBecomeFirstResponder: Bool { send != nil }
        var hasText: Bool { true }
        var isSecureTextEntry = false
        var textContentType: UITextContentType!
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var autocorrectionType: UITextAutocorrectionType = .no
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        }

        override func resignFirstResponder() -> Bool {
            let hadFocus = isFirstResponder
            let resigned = super.resignFirstResponder()
            if resigned && hadFocus {
                DispatchQueue.main.async { [weak self] in self?.dismissed?() }
            }
            return resigned
        }

        func insertText(_ text: String) {
            guard isFirstResponder else { return }
            switch text {
            case "\n", "\r", "\r\n":
                send?(.key(hidUsage: HIDKey.returnOrEnter, down: true, modifiers: 0))
            case "\t":
                send?(.key(hidUsage: HIDKey.tab, down: true, modifiers: 0))
            default:
                send?(.text(text))
            }
        }

        func deleteBackward() {
            guard isFirstResponder else { return }
            send?(.key(hidUsage: HIDKey.deleteBackward, down: true, modifiers: 0))
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let unhandled = presses.filter { press in
                guard isFirstResponder, let key = press.key else { return true }
                let modifiers = key.modifierFlags.subtracting([.numericPad, .alphaShift])
                guard modifiers.subtracting(.shift).isEmpty else { return false }
                let input = InputEvent.key(hidUsage: UInt16(key.keyCode.rawValue), down: true,
                                           modifiers: UInt64(modifiers.rawValue))
                guard ScopedFieldFocus.accepts(input) else { return true }
                send?(input)
                return false
            }
            if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
        }
    }
}

/// UIKit keeps the editable segment and its selection so native keyboards can revise earlier words
/// and reuse marked text. The visible field and all pointer input belong to the Mac picture.
struct InlineFieldInput: UIViewRepresentable {
    let wantsKeyboard: Bool
    let canFocus: Bool
    var multiline = true
    let backspaceEnabled: Bool
    var submitEnabled = false
    var literalInput = false
    let commit: (String, Bool, Bool) -> Void
    let dismissed: () -> Void

    func makeUIView(context: Context) -> Editor {
        Editor(frame: .zero, textContainer: nil)
    }

    func updateUIView(_ view: Editor, context: Context) {
        view.commit = commit
        view.dismissed = dismissed
        view.multiline = multiline
        view.backspaceEnabled = backspaceEnabled
        view.submitEnabled = submitEnabled
        view.returnKeyType = multiline ? .default : (submitEnabled ? .go : .done)
        view.autocorrectionType = literalInput ? .no : .default
        view.autocapitalizationType = literalInput ? .none : .sentences
        view.spellCheckingType = literalInput ? .no : .default
        view.smartQuotesType = literalInput ? .no : .default
        view.smartDashesType = literalInput ? .no : .default
        view.setFocus(wantsKeyboard && canFocus)
    }

    static func dismantleUIView(_ view: Editor, coordinator: ()) {
        view.commit = nil
        view.dismissed = nil
        view.setFocus(false)
    }

    final class Editor: UITextView, UITextViewDelegate {
        var commit: ((String, Bool, Bool) -> Void)?
        var dismissed: (() -> Void)?
        private var wantsFocus = false
        private var reading = false
        var multiline = true
        var backspaceEnabled = false
        var submitEnabled = false

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            backgroundColor = .clear
            textColor = .clear
            tintColor = .clear
            isOpaque = false
            accessibilityLabel = "Mac text field"
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            textDragInteraction?.isEnabled = false
            delegate = self
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateFocus()
        }

        func setFocus(_ wantsFocus: Bool) {
            guard self.wantsFocus != wantsFocus else { return }
            self.wantsFocus = wantsFocus
            updateFocus()
        }

        private func updateFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.wantsFocus, self.window != nil, !self.isFirstResponder {
                    self.becomeFirstResponder()
                } else if !self.wantsFocus, self.isFirstResponder {
                    self.resignFirstResponder()
                }
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            // UIKit may commit the final marked word synchronously as the keyboard closes.
            // Dismantling a revoked field clears the callback before resigning.
            publishUnmarkedText()
            guard wantsFocus, window != nil else { return }
            wantsFocus = false
            dismissed?()
        }

        func textViewDidChange(_ textView: UITextView) { readCommittedText() }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard !multiline, replacement == "\n" else { return true }
            if submitEnabled {
                unmarkText()
                publishUnmarkedText(submitting: true)
            }
            resignFirstResponder()
            return false
        }

        private func publishUnmarkedText(deletingBeforeSegment: Bool = false, submitting: Bool = false) {
            guard markedTextRange == nil, let text, !text.contains("\u{fffc}") else { return }
            let committed = multiline ? text : InlineFieldEdit.normalized(text).replacingOccurrences(of: "\n", with: " ")
            commit?(committed, deletingBeforeSegment, submitting)
        }

        override func deleteBackward() {
            guard backspaceEnabled, wantsFocus, isFirstResponder, window != nil, markedTextRange == nil,
                  selectedRange.location == 0, selectedRange.length == 0 else {
                super.deleteBackward()
                readCommittedText()
                return
            }
            // UIKit has no local character before this caret. Publish the current segment now so
            // this Delete follows any local edits that are still waiting for the delegate callback.
            publishUnmarkedText(deletingBeforeSegment: true)
        }

        override func replace(_ range: UITextRange, withText text: String) {
            super.replace(range, withText: text)
            readCommittedText()
        }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            super.setMarkedText(markedText, selectedRange: selectedRange)
            readCommittedText()
        }

        override func unmarkText() {
            super.unmarkText()
            readCommittedText()
        }

        private func readCommittedText() {
            guard !reading else { return }
            reading = true
            // UIKit may call the delegate before it updates markedTextRange during the same edit.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                guard self.wantsFocus, self.isFirstResponder else { return }
                self.publishUnmarkedText()
            }
        }
    }
}
#endif
