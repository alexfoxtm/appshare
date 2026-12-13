import AppKit
import ApplicationServices
import Carbon
import os

private struct ObservedField: @unchecked Sendable {
    let element: AXUIElement
    let epoch: UInt64
}

private final class ScopedFieldFocusObservation: @unchecked Sendable {
    let epoch = ScopedFieldFocusEpoch()
    private let app: AXUIElement
    private let window: AXUIElement
    private let pid: pid_t
    private let boundField = OSAllocatedUnfairLock<ObservedField?>(initialState: nil)
    private let observer: AXObserver
    private var activation: NSObjectProtocol?
    private var deactivation: NSObjectProtocol?

    init?(app: AXUIElement, window: AXUIElement, pid: pid_t) {
        self.app = app
        self.window = window
        self.pid = pid
        var observerReference: AXObserver?
        let result = AXObserverCreate(pid, { _, element, name, context in
            guard let context else { return }
            Unmanaged<ScopedFieldFocusObservation>.fromOpaque(context).takeUnretainedValue()
                .handleFocusNotification(element, name: name as String)
        }, &observerReference)
        guard result == .success, let observer = observerReference else { return nil }
        self.observer = observer
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, context) == .success else {
            return nil
        }
        AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let active = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            if active != self.pid { self.epoch.advance() }
        }
        deactivation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let self else { return }
            let inactive = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            if inactive == self.pid { self.epoch.advance() }
        }
    }

    func setBoundField(_ binding: (field: AXUIElement, epoch: UInt64)?) {
        boundField.withLock { $0 = binding.map { ObservedField(element: $0.field, epoch: $0.epoch) } }
    }

    private typealias FocusNotification = ScopedFieldFocusNotification<AXUIElement>
    private static let logger = Logger(subsystem: "dev.appshare.mac", category: "inline")
    private let nextRetentionLog = OSAllocatedUnfairLock(initialState: 0.0)

    private func handleFocusNotification(_ element: AXUIElement, name: String) {
        let notification: FocusNotification
        switch name {
        case kAXFocusedUIElementChangedNotification: notification = .editor(element)
        case kAXFocusedWindowChangedNotification: notification = .window(element)
        default: return
        }
        let expectedEpoch = epoch.current
        guard let binding = boundField.withLock({ $0 }), binding.epoch == expectedEpoch else {
            epoch.record(preserving: false, ifCurrent: expectedEpoch)
            return
        }
        let decision = notification.evaluate(
            boundEditor: binding.element, app: app, window: window,
            appFocus: { self.appFocus }, hasExpectedPID: { self.hasExpectedPID($0) },
            focusedWindow: { Self.focusSample(app, attribute: kAXFocusedWindowAttribute) },
            focusedElement: { Self.focusSample(app, attribute: kAXFocusedUIElementAttribute) },
            editorRelation: { self.editorRelation($0, field: binding.element) }
        )

        let outcome = epoch.record(preserving: decision.preservesEpoch, ifCurrent: expectedEpoch)
        if outcome == .retained {
            guard decision.reason == .matchingEditorCannotComplete || decision.retriedWindow else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard nextRetentionLog.withLock({ next in
                guard now >= next else { return false }
                next = now + 1
                return true
            }) else { return }
        }
        Self.logger.notice("""
            focus.notification event=\(notification.kind, privacy: .public) callback=\(decision.callback.rawValue, privacy: .public) \
            window=\(decision.window.rawValue, privacy: .public) windowRetried=\(decision.retriedWindow) \
            editor=\(decision.editor.rawValue, privacy: .public) appFocus=\(decision.appFocus.rawValue, privacy: .public) \
            reason=\(decision.reason.rawValue, privacy: .public) epoch=\(outcome.rawValue, privacy: .public)
            """)
    }

    private var appFocus: FocusNotification.AppFocus {
        if IsSecureEventInputEnabled() { return .secureInput }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid ? .frontmost : .notFrontmost
    }

    private func hasExpectedPID(_ element: AXUIElement) -> Bool {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
    }

    private func editorRelation(_ focused: AXUIElement, field: AXUIElement) -> FocusNotification.EditorRelation {
        if CFEqual(focused, field) {
            return hasExpectedPID(focused) && ScopedAXAccess.unprotected(focused, prepare: Self.prepare)
                ? .sameEditor : .unproved
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.12
        let withinBudget = { ProcessInfo.processInfo.systemUptime < deadline }
        guard let path = ScopedAXPath.resolve(
            from: focused, through: window, withinBudget: withinBudget,
            allowed: { element in
                self.hasExpectedPID(element) && ScopedAXAccess.unprotected(element, prepare: Self.prepare)
            },
            parent: { Self.readElement($0, attribute: kAXParentAttribute) }
        ) else { return .unproved }
        for candidate in path.dropLast() {
            guard withinBudget(), let isEditor = ScopedAXAccess.textEditor(candidate, prepare: Self.prepare),
                  withinBudget() else { return .unproved }
            if isEditor { return CFEqual(candidate, field) ? .sameEditor : .differentEditor }
        }
        return .unproved
    }

    private static func prepare(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.025) == .success
    }

    private static func focusSample(_ element: AXUIElement, attribute: String)
        -> FocusNotification.Sample {
        guard prepare(element) else { return .unavailable }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if status == .cannotComplete { return .cannotComplete }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unavailable }
        return .element(unsafeBitCast(value, to: AXUIElement.self))
    }

    private static func readElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard case .element(let value) = focusSample(element, attribute: attribute) else { return nil }
        return value
    }

    deinit {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        if let deactivation { NSWorkspace.shared.notificationCenter.removeObserver(deactivation) }
    }
}

extension ScopedFieldEditor where Element == AXUIElement {
    static func observing(window: AXUIElement, app: AXUIElement, pid: pid_t) -> ScopedFieldEditor? {
        guard let observation = ScopedFieldFocusObservation(app: app, window: window, pid: pid) else { return nil }
        let ax = Accessibility(
            owner: { element in
                AXUIElementSetMessagingTimeout(element, 0.08)
                var owner: pid_t = 0
                return AXUIElementGetPid(element, &owner) == .success ? owner : nil
            },
            parent: { Self.readElement($0, attribute: kAXParentAttribute) },
            isUnprotected: Self.unprotected,
            isEditor: { ScopedAXAccess.textEditor($0, prepare: Self.prepare) },
            focused: {
                guard !IsSecureEventInputEnabled(),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let focusedWindow = Self.readElement(app, attribute: kAXFocusedWindowAttribute),
                      CFEqual(focusedWindow, window) else { return nil }
                return Self.readElement(app, attribute: kAXFocusedUIElementAttribute)
            },
            focus: { element in
                guard !IsSecureEventInputEnabled() else { return false }
                if Self.settable(element, attribute: kAXFocusedAttribute) == true,
                   AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                    return true
                }
                guard Self.prepare(element) else { return false }
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            },
            focusEpoch: { observation.epoch.current },
            writeMode: Self.insertionMode,
            write: { element, mode, text in
                let attribute: String
                switch mode {
                case .selectedText: attribute = kAXSelectedTextAttribute
                case .emptyValue: attribute = kAXValueAttribute
                }
                guard !IsSecureEventInputEnabled(), Self.prepare(element) else { return false }
                return AXUIElementSetAttributeValue(element, attribute as CFString, text as CFString) == .success
            },
            verified: Self.verified,
            prepareCaret: Self.prepareCaret,
            onBindingChange: { observation.setBoundField($0) }
        )
        return ScopedFieldEditor(window: window, pid: pid, accessibility: ax)
    }

    /// Collapse an initial non-empty selection or move a newly focused offset-0 caret to the end
    /// of existing text, waiting briefly for asynchronous Chromium/Electron selection updates.
    private static func prepareCaret(_ field: AXUIElement, moveToEnd: Bool) async {
        guard !IsSecureEventInputEnabled(),
              let raw = read(field, attribute: kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return }
        var selection = CFRange()
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cfRange, &selection),
              selection.location >= 0, selection.length >= 0,
              settable(field, attribute: kAXSelectedTextRangeAttribute) == true else { return }
        let targetLocation: Int?
        if selection.length > 0 {
            // Keep Chrome omnibox full-URL select-all so typing replaces or Backspace clears it.
            if selection.location == 0, characterCount(field).1 == selection.length,
               ScopedAXAccess.chromeSearchControl(field, prepare: prepare) {
                return
            }
            targetLocation = selection.location + selection.length
        } else if selection.location == 0 {
            let count = characterCount(field).1 ?? (read(field, attribute: kAXValueAttribute) as? String)?.utf16.count ?? 0
            let rawValue = count == 1 ? (read(field, attribute: kAXValueAttribute) as? String) : nil
            // Ignore empty structural placeholders (LF or zero-width space) in contenteditable editors.
            if count > 0, rawValue != "\n", rawValue != "\u{200B}" {
                targetLocation = count
            } else {
                targetLocation = nil
            }
        } else {
            targetLocation = nil
        }
        guard let location = targetLocation, (0...10_000_000).contains(location) else { return }
        var target = CFRange(location: location, length: 0)
        guard let value = AXValueCreate(.cfRange, &target), prepare(field),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success else { return }
        for delay in [0, 12, 20, 30] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled else { return }
            if collapsedCaret(read(field, attribute: kAXSelectedTextRangeAttribute)) == location { return }
        }
    }

    private static func prepare(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.025) == .success
    }

    private static func unprotected(_ element: AXUIElement) -> Bool {
        ScopedAXAccess.unprotected(element, prepare: prepare)
    }

    private static func insertionMode(_ field: AXUIElement) -> Write? {
        guard let selectionSettable = settable(field, attribute: kAXSelectedTextAttribute) else { return nil }
        if selectionSettable {
            let (status, value) = attribute(field, kAXSelectedTextRangeAttribute)
            switch status {
            case .success:
                guard let location = collapsedCaret(value) else { return nil }
                let (countStatus, count) = characterCount(field)
                switch countStatus {
                case .success:
                    guard let count, location <= count else { return nil }
                    return .selectedText(at: location, previousLength: count)
                case .attributeUnsupported, .noValue:
                    return .selectedText(at: location, previousLength: nil)
                default:
                    return nil
                }
            case .attributeUnsupported, .noValue:
                break
            default:
                return nil
            }
        }
        // Chromium may expose AXValue before exposing a writable selection on a contenteditable.
        // Only use the whole-value setter when the existing content is proved empty.
        guard settable(field, attribute: kAXValueAttribute) == true, characterCount(field).1 == 0,
              (read(field, attribute: kAXValueAttribute) as? String)?.isEmpty == true else { return nil }
        return .emptyValue
    }

    private static func characterCount(_ field: AXUIElement) -> (AXError, Int?) {
        let (status, value) = attribute(field, kAXNumberOfCharactersAttribute)
        guard status == .success, let value, CFGetTypeID(value) == CFNumberGetTypeID(),
              let count = value as? Int, (0...10_000_000).contains(count) else { return (status, nil) }
        return (status, count)
    }

    private static func collapsedCaret(_ raw: CFTypeRef?) -> Int? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let range = unsafeBitCast(raw, to: AXValue.self)
        var selection = CFRange()
        guard AXValueGetValue(range, .cfRange, &selection), (0...10_000_000).contains(selection.location),
              selection.length == 0 else { return nil }
        return selection.location
    }

    private static func verified(_ field: AXUIElement, mode: Write, text: String) -> Bool {
        let length = text.utf16.count
        let start: Int
        switch mode {
        case .selectedText(let caret, let count):
            guard collapsedCaret(read(field, attribute: kAXSelectedTextRangeAttribute)) == caret + length else { return false }
            if let count { return characterCount(field).1 == count + length }
            start = caret
        case .emptyValue:
            guard characterCount(field).1 == length else { return false }
            start = 0
        }
        var range = CFRange(location: start, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return false }
        var found: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &found) == .success,
              let inserted = found as? String else { return false }
        return inserted.utf16.elementsEqual(text.utf16)
    }

    private static func settable(_ element: AXUIElement, attribute: String) -> Bool? {
        ScopedAXAccess.settable(element, attribute, prepare: prepare)
    }

    private static func readElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let result = read(element, attribute: attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(result, to: AXUIElement.self)
    }

    private static func read(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        let (status, value) = Self.attribute(element, attribute)
        return status == .success ? value : nil
    }

    private static func attribute(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        guard prepare(element) else { return (.cannotComplete, nil) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (status, value)
    }
}
