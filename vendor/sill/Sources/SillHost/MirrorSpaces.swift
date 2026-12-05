import AppKit
import Darwin

/// Reads the Mac's Space topology. The only write is AXPress on a verified Mission Control button.
@MainActor
enum MirrorSpaces {
    struct Desk: Equatable {
        let display: UInt32
        let current: String
        let ids: [String]
    }

    struct Snapshot: Equatable {
        let selected: Desk
        let others: [Desk]
    }

    private typealias Connection = @convention(c) () -> Int32
    private typealias DisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias WindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let system: (Connection, DisplaySpaces, WindowSpaces)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(library, "CGSMainConnectionID"),
              let displays = dlsym(library, "CGSCopyManagedDisplaySpaces"),
              let windows = dlsym(library, "SLSCopySpacesForWindows") else { return nil }
        return (unsafeBitCast(connection, to: Connection.self), unsafeBitCast(displays, to: DisplaySpaces.self),
                unsafeBitCast(windows, to: WindowSpaces.self))
    }()

    static func snapshot(display: UInt32, composed: Bool = true) -> Snapshot? {
        guard let (connection, displays, windows) = system,
              (CFPreferencesCopyAppValue("spans-displays" as CFString, "com.apple.spaces" as CFString) as? NSNumber)?.boolValue != true,
              let rows = displays(connection())?.takeRetainedValue() as? [[String: Any]], !rows.isEmpty else { return nil }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0, count <= 64 else { return nil }
        var active = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &active, &count) == .success else { return nil }
        var known: [String: UInt32] = [:]
        for id in active.prefix(Int(count)) {
            guard let uuid = WindowCatalog.displayUUID(id)?.lowercased(), known.updateValue(id, forKey: uuid) == nil else { return nil }
        }
        var desks: [Desk] = []
        var used: Set<String> = []
        for row in rows {
            guard let uuid = (row["Display Identifier"] as? String)?.lowercased(),
                  let id = known[uuid] ?? (uuid == "main" && known.count == 1 ? known.values.first : nil),
                  let current = spaceID((row["Current Space"] as? [String: Any])?["id64"]),
                  let values = row["Spaces"] as? [[String: Any]], !values.isEmpty else { return nil }
            let ids = values.compactMap { spaceID($0["id64"]) }
            guard ids.count == values.count, ids.contains(current), !desks.contains(where: { $0.display == id }),
                  ids.allSatisfy({ used.insert($0).inserted }) else { return nil }
            desks.append(Desk(display: id, current: current, ids: ids))
        }
        guard let selected = desks.first(where: { $0.display == display }) else { return nil }
        if composed {
            let visible = Set(desks.map(\.current))
            guard let normalWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
            for window in normalWindows where (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
                guard let id = window[kCGWindowNumber as String] as? NSNumber,
                      let memberships = windows(connection(), 7, [id] as CFArray)?.takeRetainedValue() as? [NSNumber],
                      memberships.contains(where: { visible.contains(String($0.uint64Value)) }) else { return nil }
            }
        }
        return Snapshot(selected: selected, others: desks.filter { $0.display != display }.sorted { $0.display < $1.display })
    }

    /// Space ids that own this window, as decimal strings. Option 7 is the membership `snapshot` uses.
    static func spaces(for windowID: CGWindowID) -> [String] {
        guard let (connection, _, windows) = system else { return [] }
        let id = NSNumber(value: UInt32(windowID))
        guard let memberships = windows(connection(), 7, [id] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return [] }
        return memberships.map { String($0.uint64Value) }
    }

    /// An unreadable tree is not proof that the overview is closed.
    static var overviewHidden: Bool {
        overview()?.isEmpty == true
    }

    static var overviewVisible: Bool {
        overview()?.isEmpty == false
    }

    static func select(_ id: String, from expected: Snapshot, authorized: () -> Bool,
                       openOverview: () -> Bool, dismissOverview: () -> Void) async -> Bool {
        let display = expected.selected.display
        guard id != expected.selected.current, let index = expected.selected.ids.firstIndex(of: id),
              authorized(), overviewHidden, snapshot(display: display) == expected, authorized(),
              openOverview() else { return false }
        let deadline = ContinuousClock.now + .seconds(2)
        var pressed = false
        var ownedOverview: [AXUIElement]?
        while !Task.isCancelled, authorized(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, authorized(), let observed = overview() else { break }
            if observed.isEmpty {
                if ownedOverview != nil { return false }
                continue
            }
            if let ownedOverview, !sameOverview(ownedOverview, observed) { return false }
            ownedOverview = observed
            guard snapshot(display: display, composed: false) == expected else { break }
            guard let buttons = spaceButtons(display: display, count: expected.selected.ids.count) else { continue }
            guard authorized(), snapshot(display: display, composed: false) == expected else { break }
            pressed = AXUIElementPerformAction(buttons[index], kAXPressAction as CFString) == .success
            break
        }
        guard pressed else {
            if !Task.isCancelled, authorized(), let ownedOverview, let observed = overview(),
               sameOverview(ownedOverview, observed) { dismissOverview() }
            return false
        }
        let settle = ContinuousClock.now + .seconds(2)
        while !Task.isCancelled, authorized(), ContinuousClock.now < settle {
            try? await Task.sleep(for: .milliseconds(100))
            guard overviewHidden, let result = snapshot(display: display) else { continue }
            guard result.selected.ids == expected.selected.ids, result.others == expected.others else { return false }
            if result.selected.current == id { return true }
            if result.selected.current != expected.selected.current { return false }
        }
        if !Task.isCancelled, authorized(), let ownedOverview, let observed = overview(),
           sameOverview(ownedOverview, observed) { dismissOverview() }
        return false
    }

    private static func sameOverview(_ first: [AXUIElement], _ second: [AXUIElement]) -> Bool {
        !first.isEmpty && first.count == second.count && zip(first, second).allSatisfy { CFEqual($0.0, $0.1) }
    }

    private static func spaceID(_ value: Any?) -> String? {
        guard let number = value as? NSNumber, number.uint64Value > 0 else { return nil }
        return String(number.uint64Value)
    }

    /// Returns no groups only after both accessibility roots have been read successfully.
    private static func overview() -> [AXUIElement]? {
        guard AXIsProcessTrusted() else { return nil }
        var displays: [AXUIElement] = []
        for bundle in ["com.apple.dock", "com.apple.WindowManager"] {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            if bundle == "com.apple.WindowManager", apps.isEmpty { continue }
            guard apps.count == 1, let app = apps.first else { return nil }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.2)
            guard let roots = children(root) else { return nil }
            for root in roots {
                var value: CFTypeRef?
                let read = AXUIElementCopyAttributeValue(root, kAXIdentifierAttribute as CFString, &value)
                if read == .noValue || read == .attributeUnsupported { continue }
                guard read == .success, let identifier = value as? String else { return nil }
                if identifier == "mc.display" { displays.append(root) }
                if identifier == "mc" {
                    // A Dock stub counts as shown, even if WindowManager has not published the buttons yet.
                    displays.append(root)
                    guard let nodes = children(root) else { return nil }
                    displays.append(contentsOf: nodes.filter { attribute($0, kAXIdentifierAttribute) as? String == "mc.display" })
                }
            }
        }
        return displays
    }

    private static func spaceButtons(display: UInt32, count: Int) -> [AXUIElement]? {
        let matching = overview()?.filter { (attribute($0, "AXDisplayID") as? NSNumber)?.uint32Value == display }
        guard let matching, matching.count == 1, let displayNode = matching.first,
              let group = onlyChild(displayNode, identifier: "mc.spaces"),
              let list = onlyChild(group, identifier: "mc.spaces.list"),
              let buttons = children(list), buttons.count == count,
              buttons.allSatisfy({ attribute($0, kAXRoleAttribute) as? String == kAXButtonRole as String }) else { return nil }
        return buttons
    }

    private static func onlyChild(_ parent: AXUIElement, identifier: String) -> AXUIElement? {
        let matches = children(parent)?.filter { attribute($0, kAXIdentifierAttribute) as? String == identifier }
        return matches?.count == 1 ? matches?.first : nil
    }

    private static func children(_ parent: AXUIElement) -> [AXUIElement]? {
        attribute(parent, kAXChildrenAttribute) as? [AXUIElement]
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
