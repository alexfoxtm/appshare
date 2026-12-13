import AppKit
import ApplicationServices
import Foundation
import StreamProtocol

/// Reads the Mac's Dock applications, in the Dock's order, read-only (kind 218, MacDock.swift).
///
/// First the Dock's own accessibility list, with AppShare's existing Accessibility trust: its application tiles,
/// each tile's file URL and running flag, in visual order (MacDockLayout). A pinned app that is closed keeps its
/// place. Without trust, or when the Dock does not answer in time, the saved pinned apps from the Dock's
/// preferences, marked `saved`: running apps that are not pinned are then missing, and the running flag comes from
/// the running applications instead. Nothing here launches, activates or changes anything.
enum MacDockReader {
    static let dockBundleID = "com.apple.dock"
    /// Each accessibility call; the whole read stops at `deadline`.
    static let messagingTimeout: Float = 0.25

    struct Snapshot: Equatable {
        let items: [MacDockLayout.Item]
        let order: String
    }

    static func read(deadline: TimeInterval = 1.5) -> Snapshot {
        if let live = live(until: ProcessInfo.processInfo.systemUptime + deadline) {
            return Snapshot(items: live, order: MacDock.liveOrder)
        }
        return Snapshot(items: saved(), order: MacDock.savedOrder)
    }

    /// The Dock's live application tiles, or nil when they cannot be read now.
    static func live(until deadline: TimeInterval) -> [MacDockLayout.Item]? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: dockBundleID)
                .first(where: { !$0.isTerminated && $0.processIdentifier > 0 }) else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let lists = children(of: app)?.filter({ role(of: $0) == kAXListRole as String }), !lists.isEmpty else { return nil }
        var best: [MacDockLayout.Item] = []
        for list in lists {
            guard ProcessInfo.processInfo.systemUptime < deadline, let tiles = children(of: list) else { return nil }
            var read: [MacDockLayout.Tile] = []
            for tile in tiles {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
                let subrole = string(tile, kAXSubroleAttribute as String)
                guard subrole == MacDockLayout.applicationSubrole else { continue }
                read.append(MacDockLayout.Tile(subrole: subrole, url: url(of: tile),
                                               running: bool(tile, "AXIsApplicationRunning"),
                                               position: position(of: tile)))
            }
            let items = MacDockLayout.items(read)
            // The Dock has one list of apps; a second list (none on current systems) never wins with fewer.
            if items.count > best.count { best = items }
        }
        return best.isEmpty ? nil : best
    }

    /// The saved pinned apps, running flags from the running applications.
    static func saved() -> [MacDockLayout.Item] {
        CFPreferencesAppSynchronize(dockBundleID as CFString)
        let value = CFPreferencesCopyAppValue("persistent-apps" as CFString, dockBundleID as CFString)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard !app.isTerminated else { return nil }
            return app.bundleURL?.resolvingSymlinksInPath().path
        })
        return MacDockLayout.savedApps(value).map { url in
            MacDockLayout.Item(url: url, running: running.contains(url.resolvingSymlinksInPath().path))
        }
    }

    // MARK: Accessibility reads

    private static func children(of element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return nil }
        return Array(array.prefix(256))
    }

    private static func role(of element: AXUIElement) -> String? { string(element, kAXRoleAttribute as String) }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func url(of element: AXUIElement) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == CFURLGetTypeID() else { return nil }
        return (value as! CFURL) as URL
    }

    private static func position(of element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }
}
