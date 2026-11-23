import AppKit
import ApplicationServices
import Carbon

/// iTerm's Window Style menu acts on its current window. Resolve it only for the exact selected
/// window, and check the target again after reading the menu and immediately before pressing it.
@MainActor
enum ITermScopedWindowStyle {
    enum Choice {
        case normal, maximized

        fileprivate var item: Item {
            switch self {
            case .normal: return Item("Normal", identifier: "Window Style.Normal", key: "2GY-cf-R3u.title")
            case .maximized: return Item("Maximized", identifier: "Window Style.Maximized", key: "yOg-Xf-9Ja.title")
            }
        }

        fileprivate var opposite: Choice { self == .normal ? .maximized : .normal }
    }

    private static let timeout: Float = 0.12

    enum PressResult {
        case rejected, sent, timedOut
    }

    static func marked(_ style: Choice, of window: AXUIElement, pid: pid_t, id: CGWindowID) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let process = exactWindow(window, app: app, pid: pid, id: id),
              let items = styleItems(in: app, process: process),
              let checked = find(style.item, in: items, bundle: process.bundleURL), isMarked(checked),
              let other = find(style.opposite.item, in: items, bundle: process.bundleURL),
              !isMarked(other) else { return false }
        return exactWindow(window, app: app, pid: pid, id: id) != nil
    }

    /// True means a press may have been delivered. The caller must observe the new mark on the
    /// exact window before using the new style. A timed-out AX press can still take effect.
    static func select(_ style: Choice, of window: AXUIElement, pid: pid_t, id: CGWindowID,
                       allowed: () -> Bool) -> Bool {
        press(style, of: window, pid: pid, id: id, allowed: allowed) != .rejected
    }

    static func press(_ style: Choice, of window: AXUIElement, pid: pid_t, id: CGWindowID,
                      allowed: () -> Bool) -> PressResult {
        guard allowed() else { return .rejected }
        let app = AXUIElementCreateApplication(pid)
        guard let process = exactWindow(window, app: app, pid: pid, id: id),
              let items = styleItems(in: app, process: process),
              let current = find(style.opposite.item, in: items, bundle: process.bundleURL), isMarked(current),
              let requested = find(style.item, in: items, bundle: process.bundleURL),
              !isMarked(requested),
              value(requested, kAXEnabledAttribute) as? Bool == true,
              exactWindow(window, app: app, pid: pid, id: id) != nil,
              !IsSecureEventInputEnabled(), allowed() else { return .rejected }
        switch AXUIElementPerformAction(requested, kAXPressAction as CFString) {
        case .success: return .sent
        case .cannotComplete: return .timedOut
        default: return .rejected
        }
    }

    private static func exactWindow(_ window: AXUIElement, app: AXUIElement, pid: pid_t,
                                    id: CGWindowID) -> NSRunningApplication? {
        guard id != kCGNullWindowID, AXIsProcessTrusted(),
              let process = NSWorkspace.shared.frontmostApplication, process.processIdentifier == pid,
              process.bundleIdentifier == "com.googlecode.iterm2", !process.isTerminated,
              let focused = element(app, kAXFocusedWindowAttribute), CFEqual(focused, window),
              let title = value(window, kAXTitleAttribute) as? String,
              let bounds = WindowSizer.frame(of: window),
              let matched = WindowSizer.scopedElement(windowID: id, pid: pid, title: title, bounds: bounds),
              CFEqual(matched, window),
              value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              value(window, "AXFullScreen") as? Bool == false,
              let current = element(app, kAXFocusedWindowAttribute), CFEqual(current, window),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return process
    }

    fileprivate struct Item {
        let title: String
        let identifier: String?
        let key: String

        init(_ title: String, identifier: String? = nil, key: String) {
            self.title = title
            self.identifier = identifier
            self.key = key
        }
    }

    private static func styleItems(in app: AXUIElement, process: NSRunningApplication) -> [AXUIElement]? {
        guard let bar = element(app, kAXMenuBarAttribute),
              let window = find(Item("Window", key: "19.title"), in: children(bar), bundle: process.bundleURL,
                                role: kAXMenuBarItemRole),
              let windowMenu = children(window).only,
              let style = find(Item("Window Style", identifier: "Window Style", key: "Va7-Bb-mhX.title"),
                               in: children(windowMenu), bundle: process.bundleURL),
              let submenu = children(style).only else { return nil }
        return children(submenu)
    }

    private static func find(_ item: Item, in children: [AXUIElement], bundle url: URL?,
                             role: String = kAXMenuItemRole) -> AXUIElement? {
        guard children.count <= 64 else { return nil }
        var identified: [AXUIElement] = []
        var named: [(AXUIElement, String)] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        for child in children {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  AXUIElementSetMessagingTimeout(child, timeout) == .success else { return nil }
            var raw: CFArray?
            let attributes = [kAXRoleAttribute, kAXIdentifierAttribute, kAXTitleAttribute] as CFArray
            guard AXUIElementCopyMultipleAttributeValues(child, attributes, [], &raw) == .success,
                  let values = raw as? [Any], values.count == 3 else { return nil }
            guard values[0] as? String == role else { continue }
            if let id = item.identifier, values[1] as? String == id { identified.append(child) }
            if let title = values[2] as? String { named.append((child, title)) }
        }
        if !identified.isEmpty { return identified.only }
        let english = named.compactMap { $0.1 == item.title ? $0.0 : nil }
        if !english.isEmpty { return english.only }
        let titles = localizedTitles(item, bundle: url)
        return named.compactMap { titles.contains($0.1) ? $0.0 : nil }.only
    }

    private static func localizedTitles(_ item: Item, bundle url: URL?) -> Set<String> {
        var titles: Set<String> = [item.title]
        // The iTerm process can have a per-app language. Use its installed menu resources rather
        // than guessing the language from AppShare's defaults. AXIdentifier takes precedence.
        if let url, let bundle = Bundle(url: url) {
            for language in bundle.localizations {
                guard let file = bundle.url(forResource: "MainMenu", withExtension: "strings",
                                            subdirectory: nil, localization: language),
                      let strings = NSDictionary(contentsOf: file),
                      let title = strings[item.key] as? String, !title.isEmpty else { continue }
                titles.insert(title)
            }
        }
        return titles
    }

    private static func isMarked(_ item: AXUIElement) -> Bool {
        (value(item, "AXMenuItemMarkChar") as? String)?.isEmpty == false
    }

    private static func children(_ item: AXUIElement) -> [AXUIElement] {
        value(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func element(_ item: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let result = value(item, attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private static func value(_ item: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(item, timeout) == .success,
              AXUIElementCopyAttributeValue(item, attribute as CFString, &result) == .success else { return nil }
        return result
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
