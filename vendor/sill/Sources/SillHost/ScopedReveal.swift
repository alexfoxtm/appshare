import AppKit
import ApplicationServices
import Carbon
import SignInVerifierCore

/// Shows one running app instance for a device's pick (kind 202), with public APIs only: Accessibility for a
/// minimized window, `unhide`/`activate` for the app, and LaunchServices' reopen for an app with no open
/// window. Runs only on an explicit pick of that same instance (process and launch, checked by the caller and
/// again here), never launches an app, and never falls back to the desktop: the caller streams only a window
/// it then verifies exactly, or reports the app unavailable.
@MainActor
enum ScopedReveal {
    private static let timeout: Float = 0.15
    private static let maxWindows = 64

    /// The app's windows as Accessibility lists them, with their titles and whether each is minimized. Empty
    /// without the Accessibility permission or when the app does not answer in time.
    static func windows(pid: pid_t) -> [(element: AXUIElement, title: String, minimized: Bool)] {
        guard let list = elements(pid: pid) else { return [] }
        return list.prefix(maxWindows).compactMap { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            var owner: pid_t = 0
            guard AXUIElementGetPid(window, &owner) == .success, owner == pid,
                  string(window, kAXRoleAttribute) == (kAXWindowRole as String),
                  string(window, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String) else { return nil }
            var minimized: CFTypeRef?
            let isMinimized = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success
                && (minimized as? Bool) == true
            return (window, string(window, kAXTitleAttribute) ?? "", isMinimized)
        }
    }

    /// A successful empty result distinguishes a windowless app from an incomplete AX lookup.
    static func hasAXWindows(pid: pid_t) -> Bool? {
        elements(pid: pid).map { !$0.isEmpty }
    }

    private static func elements(pid: pid_t) -> [AXUIElement]? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return value(app, kAXWindowsAttribute) as? [AXUIElement]
    }

    /// A retained WindowServer surface is insufficient evidence of an open window. Every non-empty
    /// title of a live standard window is included, even when several windows share it. The Boolean
    /// is true when at least one of those windows is minimized, and false when none is. An empty
    /// title stays out: it does not identify a window. `standardWindowCounts` is the minimized and
    /// not-minimized counts for that title, so the list can still separate the two.
    static func uniqueWindowStates(pid: pid_t) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for (title, group) in Dictionary(grouping: windows(pid: pid), by: \.title) where !title.isEmpty && !group.isEmpty {
            let minimized = group.filter(\.minimized).count
            states[title] = minimized > 0
            states[standardWindowCountKey(title, minimized: minimized, open: group.count - minimized)] = true
        }
        return states
    }

    /// Minimized and not-minimized standard-window counts stored beside `title` for the running list.
    /// Absent when `states` only has the Boolean the checks inject.
    nonisolated static func standardWindowCounts(_ states: [String: Bool], title: String) -> (minimized: Int, open: Int)? {
        let suffix = "\u{0}\(title)"
        for key in states.keys where states[key] == true && key.hasPrefix(countKeyPrefix) && key.hasSuffix(suffix) {
            let body = key.dropFirst(countKeyPrefix.count).dropLast(suffix.count)
            let parts = body.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[2].isEmpty,
                  let minimized = Int(parts[0]), let open = Int(parts[1]),
                  minimized >= 0, open >= 0, minimized + open > 0 else { continue }
            return (minimized, open)
        }
        return nil
    }

    private nonisolated static let countKeyPrefix = "\u{0}sill-ax:"

    private nonisolated static func standardWindowCountKey(_ title: String, minimized: Int, open: Int) -> String {
        "\(countKeyPrefix)\(minimized):\(open):\u{0}\(title)"
    }

    /// Unminimizes and raises the minimized window titled `title` after the person picks it.
    /// A window that is not minimized may share the title; the one minimized window is still this one.
    /// Two minimized windows with the title stay as they are: the pick cannot say which one it was.
    static func unminimize(pid: pid_t, title: String, allowsAction: () -> Bool = { true }) -> Bool {
        guard !title.isEmpty else { return false }
        let minimized = windows(pid: pid).filter { $0.title == title && $0.minimized }
        guard minimized.count == 1, let window = minimized.first, allowsAction() else { return false }
        guard AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        else { return false }
        if allowsAction() { AXUIElementPerformAction(window.element, kAXRaiseAction as CFString) }
        return true
    }

    /// The title of the app's main (else focused) window, as Accessibility names it.
    static func mainWindowTitle(pid: pid_t) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value,
               CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = value as! AXUIElement
                AXUIElementSetMessagingTimeout(window, timeout)
                if let title = string(window, kAXTitleAttribute) { return title }
            }
        }
        return nil
    }

    /// WindowServer can retain an ordered-out surface after an agent closes its window.
    /// A same-owner AX standard window still represents an open window, even on another Space.
    static func hasDocumentWindow(pid: pid_t, until: TimeInterval) -> Bool? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        return hasDocumentWindow(root, pid: pid) { element, attribute in
            let remaining = until - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, AXUIElementSetMessagingTimeout(element, min(timeout, Float(remaining))) == .success else {
                return nil
            }
            return value(element, attribute)
        }
    }

    private static func hasDocumentWindow(_ root: AXUIElement, pid: pid_t,
                                          read: (AXUIElement, String) -> CFTypeRef?) -> Bool? {
        guard let windows = read(root, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var complete = windows.count <= maxWindows
        for window in windows.prefix(maxWindows) {
            var owner: pid_t = 0
            guard AXUIElementGetPid(window, &owner) == .success, owner == pid,
                  let role = read(window, kAXRoleAttribute) as? String else {
                complete = false
                continue
            }
            guard role == kAXWindowRole as String else { continue }
            let subrole = read(window, kAXSubroleAttribute) as? String
            if AgentAppReveal.isDocumentWindow(role: role, subrole: subrole) { return true }
            if subrole == nil { complete = false }
        }
        return complete ? false : nil
    }

    /// The app's reopen (as a click on its Dock icon would send), only while this exact instance is the one
    /// running copy of its bundle. Start the bounded window lookup immediately: LaunchServices completion
    /// can be late and does not establish that a window opened. `allowed` (a Dock open's tile and installation)
    /// is read after the running-application enumeration, immediately before the request.
    static func reopen(_ app: NSRunningApplication, launched: WindowOwnerLaunch, allowed: () -> Bool = { true }) -> Bool {
        guard let url = app.bundleURL, let bundleID = app.bundleIdentifier, launched.matches(app),
              NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter({ !$0.isTerminated }).map(\.processIdentifier) == [app.processIdentifier] else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        guard allowed(), launched.matches(app) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
        return true
    }

    /// Reopens an app macOS lists with no process id. The running-applications list still has its
    /// bundle and URL. `NSRunningApplication(processIdentifier: -1)` is not used, and Accessibility
    /// is not asked to create an application element for pid -1. `allowed` is read after the enumeration,
    /// immediately before the request.
    static func reopen(bundleID: String, bundleURL: URL, allowed: () -> Bool = { true }) -> Bool {
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return false }
        let running = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && ($0.bundleIdentifier ?? "").lowercased() == id
        }
        guard running.count == 1, let app = running.first, let url = app.bundleURL,
              bundleURL.isFileURL, InstalledApps.matchesBundle(at: url, verifiedPath: bundleURL.resolvingSymlinksInPath().path) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        guard allowed() else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
        return true
    }

    /// A Dock reopen of windowless TextEdit can present a file chooser. Use its native New
    /// command for an explicit app pick, with the target still frontmost and windowless.
    static func newBlankTextEditDocument(_ app: NSRunningApplication, launched: WindowOwnerLaunch,
                                        allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        guard app.bundleIdentifier == "com.apple.TextEdit",
              app.bundleURL?.path == "/System/Applications/TextEdit.app",
              hasAXWindows(pid: pid) == false else { return false }
        return pressCommand(menu: "File", name: "New", key: "n", app: app, launched: launched) {
            allowed() && hasAXWindows(pid: pid) == false && hasKnownWindow(pid: pid) == false
        }
    }

    /// Finder's Dock reopen can activate the desktop without opening a file browser. On an explicit
    /// app pick, press New Finder Window only with no existing AX standard window. Return the ids
    /// present just before the press so the caller can prove the resulting window is new.
    static func newFinderWindow(_ app: NSRunningApplication, launched: WindowOwnerLaunch,
                                allowed: () -> Bool) -> Set<CGWindowID>? {
        let pid = app.processIdentifier
        let bundlePath = "/System/Library/CoreServices/Finder.app"
        guard app.bundleIdentifier == "com.apple.finder", app.bundleURL?.path == bundlePath,
              allowed(), launched.matches(app),
              RunningCode.valid(pid: pid, requirement: "anchor apple and identifier \"com.apple.finder\"",
                                path: bundlePath + "/Contents/MacOS/Finder") else { return nil }
        var before: Set<CGWindowID>?
        let pressed = pressCommand(menu: "File", name: "New Finder Window", key: "n", app: app, launched: launched) {
            guard allowed(), let ids = finderWindowIDsWithoutStandardWindow(pid: pid), allowed() else { return false }
            before = ids
            return true
        }
        return pressed ? before : nil
    }

    static func isStandardFinderWindow(windowID: CGWindowID, pid: pid_t, title: String, frame: CGRect) -> Bool {
        guard let element = WindowSizer.scopedElement(windowID: windowID, pid: pid, title: title, bounds: frame) else {
            return false
        }
        return string(element, kAXSubroleAttribute) == kAXStandardWindowSubrole
    }

    private static func finderWindowIDsWithoutStandardWindow(pid: pid_t) -> Set<CGWindowID>? {
        guard let axWindows = elements(pid: pid), axWindows.count <= maxWindows else { return nil }
        for element in axWindows {
            AXUIElementSetMessagingTimeout(element, timeout)
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
                  let role = string(element, kAXRoleAttribute) else { return nil }
            if role == kAXWindowRole {
                guard let subrole = string(element, kAXSubroleAttribute), subrole != kAXStandardWindowSubrole else {
                    return nil
                }
            }
        }
        guard let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var ids = Set<CGWindowID>()
        for window in windows where (window[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let id = window[kCGWindowNumber as String] as? CGWindowID else { return nil }
            ids.insert(id)
        }
        return ids
    }

    /// Activity Monitor's Window menu can show its main window on another Space even after
    /// application activation leaves it there. The exact existing window must still be present.
    static func showActivityMonitorWindow(_ app: NSRunningApplication, launched: WindowOwnerLaunch,
                                          windowID: CGWindowID, title: String, allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        guard app.bundleIdentifier == "com.apple.ActivityMonitor",
              app.bundleURL?.path == "/System/Applications/Utilities/Activity Monitor.app",
              app.localizedName == title else { return false }
        return pressCommand(menu: "Window", name: title, key: "1", app: app, launched: launched) {
            guard allowed(),
                  let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]],
                  let window = windows.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID })
            else { return false }
            return (window[kCGWindowOwnerPID as String] as? pid_t) == pid
                && (window[kCGWindowLayer as String] as? Int) == 0
                && (window[kCGWindowName as String] as? String) == title
                && (window[kCGWindowIsOnscreen as String] as? Bool) != true
        }
    }

    /// Inspect the closed status menus by Accessibility. Some apps only publish their
    /// commands once a menu is shown. Leave those menus alone and use the picker note.
    static func showStatusItemWindow(_ app: NSRunningApplication, until: TimeInterval, agentApp: Bool,
                                     allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        guard pid > 0 else { return false }
        let end = min(until, ProcessInfo.processInfo.systemUptime + AgentAppReveal.Budget.menuReadLimit)
        func isCurrent(windowless: @autoclosure () -> Bool = true) -> Bool {
            ProcessInfo.processInfo.systemUptime < end
                && AgentAppReveal.canTryStatusMenu(trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled(),
                                                  sameLaunch: allowed(), windowless: windowless())
        }
        func prepare(_ element: AXUIElement) -> Bool {
            let remaining = end - ProcessInfo.processInfo.systemUptime
            var owner: pid_t = 0
            return remaining > 0 && AXUIElementGetPid(element, &owner) == .success && owner == pid
                && AXUIElementSetMessagingTimeout(element, min(timeout, Float(remaining))) == .success
        }
        func read(_ element: AXUIElement, _ name: String, optional: Bool = false) -> CFTypeRef? {
            guard prepare(element) else { return nil }
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
            case .success: return value
            case .attributeUnsupported, .noValue: return optional ? kCFNull : nil
            default: return nil
            }
        }
        func menuChildren(_ element: AXUIElement) -> [AXUIElement]? {
            guard let list = read(element, kAXChildrenAttribute) as? [AXUIElement], list.count <= maxWindows
            else { return nil }
            return list
        }
        func windowless(_ root: AXUIElement) -> Bool {
            canOpenWindow(app, hasDocument: hasDocumentWindow(root, pid: pid) { read($0, $1) }, agentApp: agentApp)
        }
        let root = AXUIElementCreateApplication(pid)
        guard isCurrent(windowless: windowless(root)), let extra = read(root, kAXExtrasMenuBarAttribute),
              CFGetTypeID(extra) == AXUIElementGetTypeID(), let items = menuChildren(extra as! AXUIElement)
        else { return false }
        let name = app.localizedName ?? ""
        var commands: [AgentAppReveal.Command] = []
        var elements: [AXUIElement] = []
        for item in items {
            guard read(item, kAXRoleAttribute) as? String == kAXMenuBarItemRole,
                  let menus = menuChildren(item), menus.count == 1, let menu = menus.first,
                  read(menu, kAXRoleAttribute) as? String == kAXMenuRole,
                  let entries = menuChildren(menu) else { return false }
            for entry in entries {
                guard let role = read(entry, kAXRoleAttribute) as? String else { return false }
                guard role == kAXMenuItemRole else { continue }
                guard let titleValue = read(entry, kAXTitleAttribute, optional: true) else { return false }
                if CFGetTypeID(titleValue) == CFNullGetTypeID() { continue }
                guard let title = titleValue as? String else { return false }
                guard AgentAppReveal.isWindowCommand(title, app: name) else { continue }
                guard let enabled = read(entry, kAXEnabledAttribute) as? Bool,
                      let children = read(entry, kAXChildrenAttribute, optional: true),
                      let mark = read(entry, kAXMenuItemMarkCharAttribute, optional: true) else { return false }
                commands.append(.init(title: title, isMenuItem: true, enabled: enabled,
                                      hasChildren: CFGetTypeID(children) != CFNullGetTypeID()
                                        && (children as? [AXUIElement])?.isEmpty != true,
                                      hasMark: CFGetTypeID(mark) != CFNullGetTypeID() && (mark as? String) != ""))
                elements.append(entry)
            }
        }
        guard let index = AgentAppReveal.commandIndex(in: commands, app: name),
              isCurrent(windowless: windowless(root)), prepare(elements[index]), isCurrent() else { return false }
        let result = AXUIElementPerformAction(elements[index], kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }

    private static func pressCommand(menu menuName: String, name: String, key: String, app: NSRunningApplication,
                                     launched: WindowOwnerLaunch, allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        func isCurrent() -> Bool {
            allowed() && !IsSecureEventInputEnabled() && launched.matches(app)
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard pid > 0, AXIsProcessTrusted(), isCurrent() else { return false }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, timeout)
        guard let menuBar = value(root, kAXMenuBarAttribute), CFGetTypeID(menuBar) == AXUIElementGetTypeID() else { return false }
        let menuItems = children(menuBar as! AXUIElement).filter {
            string($0, kAXRoleAttribute) == kAXMenuBarItemRole && string($0, kAXTitleAttribute) == menuName
        }
        guard menuItems.count == 1, let selected = menuItems.first else { return false }
        let menus = children(selected)
        guard menus.count == 1, let menu = menus.first, string(menu, kAXRoleAttribute) == kAXMenuRole else { return false }
        let commands = children(menu).filter {
            string($0, kAXRoleAttribute) == kAXMenuItemRole && string($0, kAXTitleAttribute) == name
                && string($0, kAXMenuItemCmdCharAttribute)?.lowercased() == key
                && (value($0, kAXMenuItemCmdModifiersAttribute) as? Int) == 0
        }
        guard commands.count == 1, let command = commands.first else { return false }
        return press(command, expectedPID: pid, allowed: isCurrent)
    }

    private static func press(_ command: AXUIElement, expectedPID: pid_t, allowed: () -> Bool) -> Bool {
        var owner: pid_t = 0
        guard (value(command, kAXEnabledAttribute) as? Bool) == true,
              AXUIElementGetPid(command, &owner) == .success, owner == expectedPID, allowed() else { return false }
        let result = AXUIElementPerformAction(command, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }

    static func canOpenWindow(_ app: NSRunningApplication, hasDocument: Bool?, agentApp: Bool) -> Bool {
        // Preserve the ordinary document-app safeguard when AX cannot describe an off-screen
        // window. Agent apps may retain ordered-out surfaces that are not open documents.
        return AgentAppReveal.canOpenWindow(hasAXWindows: hasDocument, agentApp: agentApp,
                                            knownWindow: hasKnownWindow(pid: app.processIdentifier),
                                            visibleIDs: visibleWindowIDs(app))
    }

    static func visibleWindowIDs(_ app: NSRunningApplication) -> Set<CGWindowID>? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var facts: [(CGWindowID, CatalogWindows.Window, Bool)] = []
        for window in windows where (window[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier {
            guard let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let frame = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: frame as CFDictionary) else { return nil }
            facts.append((id, CatalogWindows.Window(title: window[kCGWindowName as String] as? String,
                                                    appName: window[kCGWindowOwnerName as String] as? String,
                                                    bundleID: app.bundleIdentifier, pid: app.processIdentifier,
                                                    layer: layer, width: bounds.width, height: bounds.height), true))
        }
        return AgentAppReveal.visibleIDs(in: facts, ownPID: WindowCatalog.ownPID)
    }

    private static func hasKnownWindow(pid: pid_t) -> Bool? {
        guard let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in windows where (window[kCGWindowOwnerPID as String] as? pid_t) == pid {
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  let frame = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: frame as CFDictionary) else { return nil }
            guard layer >= 0, bounds.width > 100, bounds.height > 100 else { continue }
            if (window[kCGWindowIsOnscreen as String] as? Bool) == true
                || (window[kCGWindowName as String] as? String)?.isEmpty == false { return true }
        }
        return false
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        AXUIElementSetMessagingTimeout(element, timeout)
        guard let list = value(element, kAXChildrenAttribute) as? [AXUIElement], list.count <= maxWindows else { return [] }
        for child in list { AXUIElementSetMessagingTimeout(child, timeout) }
        return list
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }
}
