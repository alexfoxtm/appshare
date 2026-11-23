import AppKit
import ApplicationServices
import Carbon
import os

private struct UncheckedAXBox: @unchecked Sendable {
    let element: AXUIElement
}

private final class ScopedFieldFocusEpoch: Sendable {
    private let version = OSAllocatedUnfairLock(initialState: UInt64(0))

    var current: UInt64 { version.withLock { $0 } }
    func advanced() { version.withLock { $0 &+= 1 } }
}

private final class ScopedFieldFocusObservation: @unchecked Sendable {
    let epoch = ScopedFieldFocusEpoch()
    private let app: AXUIElement
    private let window: AXUIElement
    private let pid: pid_t
    private let boundField = OSAllocatedUnfairLock<UncheckedAXBox?>(initialState: nil)
    private let observer: AXObserver
    private var activation: NSObjectProtocol?

    init?(app: AXUIElement, window: AXUIElement, pid: pid_t) {
        self.app = app
        self.window = window
        self.pid = pid
        var observerReference: AXObserver?
        let result = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<ScopedFieldFocusObservation>.fromOpaque(context).takeUnretainedValue().handleFocusNotification()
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
            if active != self.pid {
                self.epoch.advanced()
            } else {
                self.handleFocusNotification()
            }
        }
    }

    func setBoundField(_ field: AXUIElement?) {
        boundField.withLock { $0 = field.map(UncheckedAXBox.init) }
    }

    /// Ignore redundant same-field focus notifications (common in Chromium, Electron and AppKit
    /// while typing the first character or opening inline completions). Advance the epoch the
    /// instant focus leaves the bound editor, shared window or app.
    private static let logger = Logger(subsystem: "dev.appshare.mac", category: "inline")

    private func handleFocusNotification() {
        guard let target = boundField.withLock({ $0?.element }) else {
            epoch.advanced()
            return
        }
        if !stillFocused(in: target) {
            Self.logger.notice("focus.epochAdvanced reason=leftField")
            epoch.advanced()
        }
    }

    private func stillFocused(in field: AXUIElement) -> Bool {
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focusedWindow = Self.readElement(app, attribute: kAXFocusedWindowAttribute),
              CFEqual(focusedWindow, window),
              let focused = Self.readElement(app, attribute: kAXFocusedUIElementAttribute) else {
            return false
        }
        // Fast path: the focused element is literally the bound editor already verified under `window`.
        if CFEqual(focused, field) {
            var owner: pid_t = 0
            return Self.prepare(focused) && AXUIElementGetPid(focused, &owner) == .success && owner == pid
                && ScopedAXAccess.unprotected(focused, prepare: Self.prepare)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.12
        let withinBudget = { ProcessInfo.processInfo.systemUptime < deadline }
        guard let path = ScopedAXPath.resolve(
            from: focused, through: window, withinBudget: withinBudget,
            allowed: { element in
                AXUIElementSetMessagingTimeout(element, 0.025)
                var owner: pid_t = 0
                return AXUIElementGetPid(element, &owner) == .success && owner == pid
                    && ScopedAXAccess.unprotected(element, prepare: Self.prepare)
            },
            parent: { Self.readElement($0, attribute: kAXParentAttribute) }
        ) else { return false }
        for candidate in path.dropLast() {
            guard withinBudget(), let isEditor = ScopedAXAccess.textEditor(candidate, prepare: Self.prepare),
                  withinBudget() else { return false }
            if isEditor { return CFEqual(candidate, field) }
        }
        return false
    }

    private static func prepare(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.025) == .success
    }

    private static func readElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard prepare(element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    deinit {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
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
