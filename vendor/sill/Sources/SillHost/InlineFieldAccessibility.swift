import AppKit
import ApplicationServices
import Carbon

/// The production Accessibility calls behind InlineFieldEditor. Every call sets a short messaging
/// timeout on the exact element first, so a stalled app costs at most tens of milliseconds.
extension InlineFieldEditor where Element == AXUIElement {
    /// Claude Desktop's composer: AXSelectedText's setter reports success and changes nothing; an
    /// exact-element AXValue write edits it (measured on 6.28899.6, Electron 45).
    static var wholeValueBundles: Set<String> { ["com.anthropic.claudefordesktop"] }

    /// Safari's smart search field. Measured on the installed build: AXValue is settable, and the
    /// caret attributes are not. Confirm by writing AXValue and reading it back.
    static var safariAddressBundles: Set<String> { ["com.apple.Safari", "com.apple.SafariTechnologyPreview"] }
    static var safariAddressIdentifier: String { "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" }

    static func accessibility(process: NSRunningApplication, fieldEditor: ScopedFieldEditor<AXUIElement>) -> InlineFieldEditor {
        let bundle = process.bundleIdentifier
        let claude = bundle.map { wholeValueBundles.contains($0) } == true
        let chrome = bundle == "com.google.Chrome"
        let safari = bundle.map { safariAddressBundles.contains($0) } == true
        func appIsCurrent() -> Bool {
            !process.isTerminated && process.bundleIdentifier == bundle
        }
        func isSafariAddressField(_ field: AXUIElement) -> Bool {
            guard safari, appIsCurrent(),
                  (read(field, kAXIdentifierAttribute) as? String) == safariAddressIdentifier else { return false }
            return ScopedAXAccess.settable(field, kAXValueAttribute, prepare: prepare) == true
        }
        func isWebEditor(_ field: AXUIElement) -> Bool {
            appIsCurrent() && read(field, "AXSelectedTextMarkerRange") != nil
        }
        func isChromeSearchControl(_ field: AXUIElement) -> Bool {
            chrome && appIsCurrent() && ScopedAXAccess.chromeSearchControl(field, prepare: ScopedAXAccess().prepare)
        }
        let isSelectionSettable: (AXUIElement) -> Bool = { field in
            ScopedAXAccess.settable(field, kAXSelectedTextRangeAttribute, prepare: prepare) == true
                && ScopedAXAccess.settable(field, kAXSelectedTextAttribute, prepare: prepare) == true
        }
        let text = Text(
            value: { field in
                let (countStatus, count) = optionalNumber(field, kAXNumberOfCharactersAttribute)
                if countStatus == .success {
                    guard let count, (0...maxValueUnits).contains(count) else { return nil }
                } else if countStatus != .attributeUnsupported && countStatus != .noValue {
                    return nil
                }
                let (valueStatus, rawValue) = attribute(field, kAXValueAttribute)
                if valueStatus == .noValue, count == 0 { return [] }
                guard valueStatus == .success, let value = rawValue as? String else { return nil }
                let units = Array(value.utf16)
                return units.count <= maxValueUnits ? units : nil
            },
            selection: { field in
                guard let raw = read(field, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
                var range = CFRange()
                guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cfRange, &range),
                      range.location >= 0, range.length >= 0, range.location <= maxValueUnits else { return nil }
                return (range.location, range.length)
            },
            setSelection: { field, location, length in
                var range = CFRange(location: location, length: length)
                guard !IsSecureEventInputEnabled(), let value = AXValueCreate(.cfRange, &range), prepare(field) else { return false }
                return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
            },
            setSelectedText: { field, segment in
                guard !IsSecureEventInputEnabled(), prepare(field) else { return false }
                return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, segment as CFString) == .success
            },
            setValue: { field, value in
                guard !IsSecureEventInputEnabled(), prepare(field) else { return false }
                return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, value as CFString) == .success
            },
            selectionSettable: isSelectionSettable,
            valueSettable: { ScopedAXAccess.settable($0, kAXValueAttribute, prepare: prepare) == true },
            multiline: { (read($0, kAXRoleAttribute) as? String) == kAXTextAreaRole },
            qualifiesWholeValue: { field in
                (claude && appIsCurrent()) || (chrome && (isChromeSearchControl(field) || isWebEditor(field)))
            },
            plainTextStyle: { field, value, previousStyle in
                if claude, appIsCurrent() { return plainTextStyle(field, value: value) }
                if isChromeSearchControl(field), !value.contains(0xfffc),
                   number(field, kAXNumberOfCharactersAttribute) == value.count,
                   ScopedAXAccess.settable(field, kAXSelectedTextRangeAttribute, prepare: prepare) == true {
                    return .chromeSearch
                }
                if chrome, isWebEditor(field),
                   isAtomicTextControl(field, value: value, previouslyVerified: previousStyle == .textControl) {
                    return .textControl
                }
                return nil
            },
            confirmsAddressValue: isSafariAddressField
        )
        let foreground = ScopedForegroundKeyboard(process: process)
        let keyboard = Keyboard(
            qualifies: { field in
                guard !isSafariAddressField(field) else { return false }
                return appIsCurrent() && foreground.available &&
                    (isWebEditor(field) || !isSelectionSettable(field)) &&
                    ScopedAXAccess.settable(field, kAXSelectedTextRangeAttribute, prepare: prepare) == true
            },
            selectedText: { field in (read(field, kAXSelectedTextAttribute) as? String).map { Array($0.utf16) } },
            prepare: { foreground.prepare($0) },
            allowsRichText: true,
            allowsBackspace: true,
            prepareUnicode: { foreground.prepareUnicode($0) },
            submitReturn: { foreground.submitReturn() }
        )
        return InlineFieldEditor(text: text, keyboard: keyboard, ownsFocus: { [weak fieldEditor] field, epoch in
            fieldEditor?.holdsFocus(field, epoch: epoch) == true
        })
    }

    /// On Chromium web controls, AXBoundsForRange gives a real caret for native input and textarea
    /// elements. A contenteditable's bounds are empty. Recheck before permitting each AXValue write.
    private static func isAtomicTextControl(_ field: AXUIElement, value: [UInt16], previouslyVerified: Bool) -> Bool {
        guard !value.contains(0xfffc), number(field, kAXNumberOfCharactersAttribute) == value.count,
              ScopedAXAccess.settable(field, kAXSelectedTextRangeAttribute, prepare: prepare) == true,
              prepare(field) else { return false }
        var children: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &children) == .success,
              children == 0 else { return false }
        // Empty controls lack a measurable caret. Only the exact control already proved by a
        // focused binding can carry its native form proof through a confirmed deletion to empty.
        if value.isEmpty { return previouslyVerified }
        var range = CFRange(location: 0, length: 0)
        guard prepare(field), let parameter = AXValueCreate(.cfRange, &range) else { return false }
        var raw: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         parameter, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        var bounds = CGRect.zero
        return AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgRect, &bounds)
            && bounds.height.isFinite && bounds.height > 0
    }

    /// Roles a plain-text draft is made of in Chromium's contenteditable: paragraphs and line breaks
    /// (AXGroup) and their text runs (AXStaticText). Anything else (a link, image, list, table,
    /// button, an attachment or mention chip) means a whole-value write could not restore it.
    static var plainTextRoles: Set<String> { [kAXGroupRole, kAXStaticTextRole] }
    static var plainTextMaxNodes: Int { 512 }
    static var plainTextMaxDepth: Int { 8 }
    /// The whole walk's budget, so a stalled app cannot hold the main actor for each node's timeout.
    static var plainTextBudget: Duration { .milliseconds(60) }

    /// Chromium exposes the plain composer's text as one uniform run with a size-only font and
    /// neutral foreground. Check the full string as well as the subtree: formatting can leave
    /// AXValue and all descendant roles unchanged.
    private static func plainTextStyle(_ field: AXUIElement, value: [UInt16]) -> PlainTextStyle? {
        guard value.count <= maxValueUnits else { return nil }
        let empty = value.isEmpty || value == [0x0a]
        let clock = ContinuousClock()
        let deadline = clock.now + plainTextBudget
        guard hasPlainTextSubtree(field, requiresText: !empty, deadline: deadline), clock.now < deadline else { return nil }
        if empty { return .empty }

        var range = CFRange(location: 0, length: value.count)
        guard prepare(field), let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var raw: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(field, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                                parameter, &raw)
        guard status == .success, clock.now < deadline, let attributed = raw as? NSAttributedString,
              attributed.length == value.count, attributed.string.utf16.elementsEqual(value) else { return nil }
        let entire = NSRange(location: 0, length: value.count)
        var effective = NSRange()
        let attributes = attributed.attributes(at: 0, longestEffectiveRange: &effective, in: entire)
        let fontKey = NSAttributedString.Key(kAXFontTextAttribute.takeUnretainedValue() as String)
        let foregroundKey = NSAttributedString.Key(kAXForegroundColorTextAttribute.takeUnretainedValue() as String)
        guard effective == entire, attributes.count == 2,
              let font = attributes[fontKey] as? [String: NSNumber], font.count == 1,
              let size = font[kAXFontSizeKey.takeUnretainedValue() as String], CFGetTypeID(size) == CFNumberGetTypeID(),
              size.doubleValue.isFinite, size.doubleValue > 0,
              let foreground = attributes[foregroundKey],
              CFGetTypeID(foreground as CFTypeRef) == CGColor.typeID else { return nil }
        let color = unsafeBitCast(foreground as CFTypeRef, to: CGColor.self)
        guard let components = color.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil)?.components,
              components.count == 4, components.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              components[3] > 0 else { return nil }
        let rgb = components.prefix(3)
        guard let lightest = rgb.max(), let darkest = rgb.min(), lightest - darkest <= 0.05 else { return nil }
        return .uniform(fontSize: size.doubleValue, foreground: components.map(Double.init))
    }

    /// Unknown roles, unreadable children or a subtree past the bounds cannot prove a safe rewrite.
    private static func hasPlainTextSubtree(_ field: AXUIElement, requiresText: Bool, deadline: ContinuousClock.Instant) -> Bool {
        var pending: [(AXUIElement, Int)] = [(field, 0)]
        var visited = 0
        var hasText = false
        let clock = ContinuousClock()
        while let (element, depth) = pending.popLast() {
            guard clock.now < deadline, let role = read(element, kAXRoleAttribute) as? String,
                  depth == 0 ? role == kAXTextAreaRole : plainTextRoles.contains(role),
                  clock.now < deadline, prepare(element) else { return false }
            if role == kAXStaticTextRole { hasText = true }
            var count: CFIndex = 0
            let status = AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count)
            if status == .noValue || status == .attributeUnsupported || (status == .success && count == 0) { continue }
            guard clock.now < deadline, status == .success, count > 0,
                  depth < plainTextMaxDepth, count <= plainTextMaxNodes - visited else { return false }
            var raw: CFArray?
            guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, count + 1, &raw) == .success,
                  let children = raw as? [AXUIElement], children.count == count else { return false }
            visited += count
            pending += children.map { ($0, depth + 1) }
        }
        return !requiresText || hasText
    }

    private static func prepare(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.025) == .success
    }

    private static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        let (status, value) = Self.attribute(element, attribute)
        return status == .success ? value : nil
    }

    private static func attribute(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        guard prepare(element) else { return (.cannotComplete, nil) }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (status, value)
    }

    private static func optionalNumber(_ element: AXUIElement, _ attribute: String) -> (AXError, Int?) {
        let (status, value) = Self.attribute(element, attribute)
        guard status == .success, let value, CFGetTypeID(value) == CFNumberGetTypeID() else { return (status, nil) }
        return (status, value as? Int)
    }

    private static func number(_ element: AXUIElement, _ attribute: String) -> Int? {
        optionalNumber(element, attribute).1
    }
}
