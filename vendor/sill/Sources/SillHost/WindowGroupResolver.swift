import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

/// Reads the window server and Accessibility for one shared window and hands `WindowGroup` its
/// snapshot (issue #340). Correlation is the host's existing one: CG window numbers from the rows,
/// `MirrorWindowSpaces.matches` for an AX element's window, and `ScopedAXAccess` for the AX tree.
/// Never a title.
@MainActor
enum WindowGroupResolver {
    struct Previous: Equatable {
        var wasSharedKey = false
        var latchedModal: UInt32?
    }

    /// One look. Nil when W is not on screen (minimized, another Space, hidden) or the window server
    /// cannot be read: there is no group to draw then.
    static func resolve(shared: UInt32, pid: pid_t, previous: Previous) -> WindowGroup.Resolution? {
        guard let rows = windowRows(), let index = rows.firstIndex(where: { $0.id == shared }) else { return nil }
        let sharedRow = rows[index]
        guard sharedRow.pid == pid else { return nil }
        let above = Array(rows[..<index])
        let access = ScopedAXAccess()
        func axElement(_ raw: CFTypeRef?) -> AXUIElement? {
            guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(raw, to: AXUIElement.self)
        }
        let app = AXUIElementCreateApplication(pid)
        _ = access.prepare(app)
        guard let axWindows = access.read(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let sharedAX = axWindows.first { MirrorWindowSpaces.matches($0, id: shared, pid: pid) }
        let focusedElement = axElement(access.read(app, kAXFocusedWindowAttribute))
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid

        func windowID(of element: AXUIElement, rows: [WindowGroup.Row]) -> UInt32? {
            if let sharedAX, CFEqual(element, sharedAX) { return shared }
            for row in rows where MirrorWindowSpaces.matches(element, id: row.id, pid: pid) { return row.id }
            return nil
        }

        func axWindow(_ element: AXUIElement, key: Bool) -> WindowGroup.AXWindow {
            let frame = self.frame(of: element, access: access)
            var parentID: UInt32?
            var parent: AXUIElement?
            var node: AXUIElement? = element
            for _ in 0..<32 {
                guard let current = node, let up = axElement(access.read(current, kAXParentAttribute)) else { break }
                parent = up
                if let id = windowID(of: up, rows: rows) ?? windowOfParent(up, rows: rows) {
                    parentID = id
                    break
                }
                node = up
            }
            _ = parent
            return WindowGroup.AXWindow(
                id: windowID(of: element, rows: rows), pid: pid,
                role: access.readString(element, kAXRoleAttribute),
                subrole: access.readString(element, kAXSubroleAttribute),
                modal: (access.read(element, kAXModalAttribute) as? Bool) ?? false,
                parentID: parentID,
                parentRole: parent.flatMap { access.readString($0, kAXRoleAttribute) },
                key: key && frontmost,
                frame: frame)
        }

        // An AX element's own window number, for a parent that is not itself one of the AX windows.
        func windowOfParent(_ element: AXUIElement, rows: [WindowGroup.Row]) -> UInt32? {
            for row in rows where MirrorWindowSpaces.matches(element, id: row.id, pid: pid) { return row.id }
            return nil
        }

        var axList: [WindowGroup.AXWindow] = []
        for element in axWindows {
            let isFocused = focusedElement.map { CFEqual($0, element) } ?? false
            axList.append(axWindow(element, key: isFocused))
        }
        var focused: WindowGroup.AXWindow?
        if let focusedElement {
            if let existing = axList.first(where: { $0.id != nil && $0.id == windowID(of: focusedElement, rows: rows) }),
               windowID(of: focusedElement, rows: rows) != nil {
                focused = existing
            } else {
                focused = axWindow(focusedElement, key: true)
            }
        }

        // Rule 4 waits: issue #340's open question is whether this Mac lists the Open and Save Panel
        // Service's window as capturable and AX ties it to W. Until a device proves both, no window
        // of another process joins.
        let panelPIDs: Set<Int32> = []
        let displays = WindowSizer.displayFrames()
        let sharedAXWindow = axList.first { $0.id == shared }
            ?? WindowGroup.AXWindow(id: shared, pid: pid, role: kAXWindowRole, key: frontmost, frame: sharedRow.bounds)
        let snapshot = WindowGroup.Snapshot(
            shared: sharedRow, sharedAX: sharedAXWindow, above: above, axWindows: axList,
            focusedAX: focused, appActive: frontmost, wasSharedKey: previous.wasSharedKey,
            latchedModal: previous.latchedModal, panelServicePIDs: panelPIDs,
            displayBounds: WindowGroup.display(holding: sharedRow.bounds, displays: displays)
                ?? displays.first,
            popUpMenuLevel: Int(CGWindowLevelForKey(.popUpMenuWindow)),
            menuBarLevel: Int(CGWindowLevelForKey(.mainMenuWindow)),
            ownPID: WindowCatalog.ownPID)
        return WindowGroup.resolve(snapshot)
    }

    /// Every on-screen row, front to back, with the owner's bundle identifier where it has one.
    private static func windowRows() -> [WindowGroup.Row]? {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] else { return nil }
        return raw.compactMap { info in
            guard let id = number(info[kCGWindowNumber as String]),
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap({
                      CGRect(dictionaryRepresentation: $0 as CFDictionary)
                  }) else { return nil }
            return WindowGroup.Row(id: id, pid: pid,
                                   layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                   bounds: bounds,
                                   alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                                   bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                                   onScreen: (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true)
        }
    }

    private static func number(_ raw: Any?) -> UInt32? {
        if let id = raw as? UInt32 { return id }
        if let id = raw as? Int, id >= 0 { return UInt32(id) }
        return (raw as? NSNumber)?.uint32Value
    }

    private static func frame(of element: AXUIElement, access: ScopedAXAccess) -> CGRect? {
        guard let position = access.read(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = access.read(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
