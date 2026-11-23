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
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return value(app, kAXWindowsAttribute) as? [AXUIElement]
    }

    /// The titles of the app's minimized standard windows that name exactly one of its windows (a title shared
    /// by two windows, minimized or not, is never listed: the pick could not tell them apart).
    static func uniquelyMinimizedTitles(pid: pid_t) -> Set<String> {
        let all = windows(pid: pid)
        var counts: [String: Int] = [:]
        for window in all { counts[window.title, default: 0] += 1 }
        return Set(all.filter { $0.minimized && !$0.title.isEmpty && counts[$0.title] == 1 }.map(\.title))
    }

    /// Unminimizes and raises the one window of the app titled `title`, if it is the only one so titled and is
    /// minimized now.
    static func unminimize(pid: pid_t, title: String) -> Bool {
        let matches = windows(pid: pid).filter { $0.title == title }
        guard matches.count == 1, let window = matches.first, window.minimized else { return false }
        guard AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        else { return false }
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        return true
    }

    /// The title of the app's main (else focused) window, as Accessibility names it.
    static func mainWindowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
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

    /// The app's reopen (as a click on its Dock icon would send), only while this exact instance is the one
    /// running copy of its bundle, so LaunchServices can only reach it. True when the instance it reached is
    /// this one.
    static func reopen(_ app: NSRunningApplication, launched: WindowOwnerLaunch) async -> Bool {
        guard let url = app.bundleURL, let bundleID = app.bundleIdentifier, launched.matches(app),
              NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter({ !$0.isTerminated }).map(\.processIdentifier) == [app.processIdentifier] else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        guard launched.matches(app),
              let reached = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration),
              reached.processIdentifier == app.processIdentifier else { return false }
        return launched.matches(reached)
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

    /// The Standalone client's menu-bar command opens its regular main window. A Dock
    /// reopen can keep that window closed even while the status item is available.
    static func showTailscaleWindow(_ app: NSRunningApplication, launched: WindowOwnerLaunch,
                                    allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        func isCurrent() -> Bool {
            allowed() && !IsSecureEventInputEnabled() && launched.matches(app)
                && hasAXWindows(pid: pid) == false
        }
        guard app.bundleIdentifier == "io.tailscale.ipn.macsys", app.bundleURL?.path == "/Applications/Tailscale.app",
              AXIsProcessTrusted(), isCurrent() else { return false }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, timeout)
        guard let extra = value(root, "AXExtrasMenuBar"), CFGetTypeID(extra) == AXUIElementGetTypeID() else { return false }
        let items = children(extra as! AXUIElement)
        guard items.count == 1, let item = items.first, string(item, kAXRoleAttribute) == kAXMenuBarItemRole else { return false }
        let menus = children(item)
        guard menus.count == 1, let menu = menus.first, string(menu, kAXRoleAttribute) == kAXMenuRole else { return false }
        let matches = children(menu).filter {
            string($0, kAXRoleAttribute) == kAXMenuItemRole && string($0, kAXTitleAttribute) == "Open Tailscale"
        }
        guard matches.count == 1, let command = matches.first else { return false }
        return press(command, expectedPID: pid, allowed: isCurrent)
    }

    private static func pressCommand(menu menuName: String, name: String, key: String, app: NSRunningApplication,
                                     launched: WindowOwnerLaunch, allowed: () -> Bool) -> Bool {
        let pid = app.processIdentifier
        func isCurrent() -> Bool {
            allowed() && !IsSecureEventInputEnabled() && launched.matches(app)
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard AXIsProcessTrusted(), isCurrent() else { return false }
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
