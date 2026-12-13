import os

final class ScopedFieldFocusEpoch: Sendable {
    enum Outcome: String { case retained, advanced, alreadyAdvanced }

    private let version = OSAllocatedUnfairLock(initialState: UInt64(0))

    var current: UInt64 { version.withLock { $0 } }

    func advance() {
        version.withLock { $0 &+= 1 }
    }

    @discardableResult
    func record(preserving: Bool, ifCurrent expected: UInt64) -> Outcome {
        version.withLock {
            guard $0 == expected else { return .alreadyAdvanced }
            if preserving { return .retained }
            $0 &+= 1
            return .advanced
        }
    }
}

/// Classifies focus notifications for epoch invalidation only.
enum ScopedFieldFocusNotification<Element: Equatable> {
    case editor(Element)
    case window(Element)

    enum Sample {
        case element(Element)
        case cannotComplete
        case unavailable
    }

    enum AppFocus: String { case frontmost, notFrontmost, secureInput }
    enum EditorRelation: String { case sameEditor, differentEditor, unproved }
    enum CallbackRelation: String {
        case unchecked, appElement, exactEditor, descendant, differentEditor, editorUnproved
        case exactWindow, otherWindow, pidUnproved
    }
    enum SampleStatus: String {
        case unread, matched, differentWindow, differentEditor, editorUnproved, cannotComplete, unavailable
    }
    enum Reason: String {
        case verified, matchingEditorCannotComplete, callbackMismatch, callbackPIDUnproved
        case windowSampleRejected, editorSampleRejected, appFocusBefore, appFocusAfter
    }

    struct Decision {
        var callback: CallbackRelation = .unchecked
        var window: SampleStatus = .unread
        var editor: SampleStatus = .unread
        var retriedWindow = false
        var appFocus: AppFocus = .frontmost
        var reason: Reason = .appFocusBefore

        var preservesEpoch: Bool { reason == .verified || reason == .matchingEditorCannotComplete }

        fileprivate func withReason(_ reason: Reason) -> Self {
            var decision = self
            decision.reason = reason
            return decision
        }
    }

    var kind: String {
        switch self {
        case .editor: return "editor"
        case .window: return "window"
        }
    }

    func evaluate(
        boundEditor field: Element, app: Element, window: Element,
        appFocus: () -> AppFocus, hasExpectedPID: (Element) -> Bool,
        focusedWindow: () -> Sample, focusedElement: () -> Sample,
        editorRelation: (Element) -> EditorRelation
    ) -> Decision {
        var decision = Decision()
        decision.appFocus = appFocus()
        guard decision.appFocus == .frontmost else { return decision }

        switch self {
        case .editor(let element):
            guard element != app else {
                decision.callback = .appElement
                return decision.withReason(.callbackMismatch)
            }
            if element == field {
                guard hasExpectedPID(element) else {
                    decision.callback = .pidUnproved
                    return decision.withReason(.callbackPIDUnproved)
                }
                decision.callback = .exactEditor
            } else {
                switch editorRelation(element) {
                case .sameEditor: decision.callback = .descendant
                case .differentEditor: decision.callback = .differentEditor
                case .unproved: decision.callback = .editorUnproved
                }
                guard decision.callback == .descendant else { return decision.withReason(.callbackMismatch) }
            }
        case .window(let element):
            guard element == window else {
                decision.callback = element == app ? .appElement : .otherWindow
                return decision.withReason(.callbackMismatch)
            }
            decision.callback = .exactWindow
        }

        var windowSample = focusedWindow()
        if case .cannotComplete = windowSample, decision.callback == .exactEditor {
            decision.retriedWindow = true
            windowSample = focusedWindow()
        }
        switch windowSample {
        case .element(let current):
            decision.window = current == window ? .matched : .differentWindow
        case .cannotComplete: decision.window = .cannotComplete
        case .unavailable: decision.window = .unavailable
        }
        guard decision.window == .matched else { return decision.withReason(.windowSampleRejected) }

        let reason: Reason
        switch focusedElement() {
        case .element(let current):
            guard current != app else {
                decision.editor = .editorUnproved
                return decision.withReason(.editorSampleRejected)
            }
            switch editorRelation(current) {
            case .sameEditor: decision.editor = .matched
            case .differentEditor: decision.editor = .differentEditor
            case .unproved: decision.editor = .editorUnproved
            }
            reason = decision.editor == .matched ? .verified : .editorSampleRejected
        case .cannotComplete:
            decision.editor = .cannotComplete
            // The reference matched the previously verified binding. Do no more AX messaging.
            reason = decision.callback == .exactEditor ? .matchingEditorCannotComplete : .editorSampleRejected
        case .unavailable:
            decision.editor = .unavailable
            reason = .editorSampleRejected
        }
        guard reason != .editorSampleRejected else { return decision.withReason(reason) }
        decision.appFocus = appFocus()
        return decision.withReason(decision.appFocus == .frontmost ? reason : .appFocusAfter)
    }
}
