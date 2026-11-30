import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The live reads the horizontal wheel gate asks for. One window-list copy per snapshot.
/// An Accessibility answer that does not complete is `.indeterminate`, not a native hit.
enum ScopedWheelHit {
    /// The process-wide Accessibility messaging timeout the popup and the divider keep.
    /// A probe sets a shorter per-read budget, then puts this value back. It never sets 0.
    static let systemTimeout: Float = 0.05

    static func buttonsDown() -> Bool {
        NSEvent.pressedMouseButtons != 0
    }

    /// `cursor` stands for the live cursor in the popup click mask (the lease's home while it holds
    /// the pointer parked). Nil reads the live cursor.
    static func localIdle(cursor: CGPoint? = nil) -> TimeInterval {
        ScopedWheelScroll.localIdle(age: { type in
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)
        }, clock: { ProcessInfo.processInfo.systemUptime }, cursor: cursor ?? CGEvent(source: nil)?.location)
    }

    /// Attached displays in the window server's top-left coordinates, full frames, so the Dock
    /// strip still counts as on a display.
    static func displayFrames() -> [CGRect] {
        guard let primary = NSScreen.screens.first?.frame.height else { return [] }
        return NSScreen.screens.map { screen in
            let frame = screen.frame
            return CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    static func snapshot(windowID: CGWindowID, pid: pid_t) -> ScopedWheelScroll.Snapshot {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .init(windows: [], liveFrame: nil)
        }
        var windows: [ScopedWheelScroll.ListedWindow] = []
        var live: CGRect?
        windows.reserveCapacity(list.count)
        for info in list {
            let row = listed(info)
            windows.append(row)
            if row.id == windowID, row.onScreen, ownerPID(info) == pid { live = row.bounds }
        }
        return .init(windows: windows, liveFrame: live)
    }

    /// The element at `point` is web content when it belongs to `pid`, reaches `window`, is not
    /// protected, and has an `AXWebArea` ancestor. The whole walk shares one `probeBudget`.
    /// A timeout or an unreadable field is `.indeterminate`. A completed read that is not web is `.native`.
    static func probe(at point: CGPoint, pid: pid_t, window: AXUIElement) -> ScopedWheelScroll.Hit {
        let deadline = ProcessInfo.processInfo.systemUptime + ScopedWheelScroll.probeBudget
        guard let timeout = remainingTimeout(until: deadline),
              let top = elementUnderPointer(at: point, timeout: timeout) else { return .indeterminate }
        if expired(deadline) { return .indeterminate }
        var owner: pid_t = 0
        if AXUIElementGetPid(top, &owner) != .success { return .indeterminate }
        if expired(deadline) { return .indeterminate }
        if owner != pid { return .native }
        return classify(from: top, isWindow: { CFEqual($0, window) },
                        parent: { parent(of: $0, deadline: deadline) },
                        pidMatches: { pidMatches($0, pid) },
                        protection: { protection(of: $0, deadline: deadline) },
                        expired: { expired(deadline) })
    }

    /// One ancestor walk. `expired` is the single deadline. A read that finishes past it is
    /// indeterminate, including a protection or role answer that arrived late. The role comes
    /// back with the protection read, so it is not copied again.
    static func classify<Element>(from leaf: Element, isWindow: (Element) -> Bool, parent: (Element) -> Element?,
                                  pidMatches: (Element) -> Bool?, protection: (Element) -> Protection,
                                  expired: () -> Bool) -> ScopedWheelScroll.Hit {
        var node = leaf
        var sawWeb = false
        for _ in 0..<48 {
            if expired() { return .indeterminate }
            switch protection(node) {
            case .indeterminate:
                return .indeterminate
            case .protected:
                if expired() { return .indeterminate }
                return .native
            case .open(let name):
                if expired() { return .indeterminate }
                if isWindow(node) { return sawWeb ? .web : .native }
                if name == "AXWebArea" { sawWeb = true }
                guard let next = parent(node) else { return .indeterminate }
                if expired() { return .indeterminate }
                guard let ownerOK = pidMatches(next) else { return .indeterminate }
                if expired() { return .indeterminate }
                if !ownerOK { return .native }
                node = next
            }
        }
        return .indeterminate
    }

    enum Protection: Equatable {
        case open(role: String)
        case protected
        case indeterminate
    }

    /// Role, subrole, then `AXProtectedContent`. An unreadable attribute is indeterminate.
    /// `missing` is unsupported or no value: the subrole may be absent, and so may protected content.
    enum AttributeRead {
        case text(String)
        case flag(Bool)
        case missing
        case unreadable
    }

    static func interpretProtection(role: AttributeRead, subrole: AttributeRead, content: AttributeRead) -> Protection {
        let roleName: String
        switch role {
        case .unreadable, .missing, .flag: return .indeterminate
        case .text(let name):
            if ScopedPopupClick.roleIsProtected(name, subrole: nil, protectedContent: nil) { return .protected }
            roleName = name
        }
        switch subrole {
        case .unreadable, .flag: return .indeterminate
        case .missing: break
        case .text(let name):
            if ScopedPopupClick.roleIsProtected(nil, subrole: name, protectedContent: nil) { return .protected }
        }
        switch content {
        case .unreadable, .text: return .indeterminate
        case .missing: return .open(role: roleName)
        case .flag(let locked): return locked ? .protected : .open(role: roleName)
        }
    }

    private static func listed(_ info: [String: Any]) -> ScopedWheelScroll.ListedWindow {
        let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap {
            CGRect(dictionaryRepresentation: $0 as CFDictionary)
        } ?? .null
        let onScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? true
        return .init(id: number(info), layer: layer(info), alpha: alpha(info), bounds: bounds,
                     onScreen: onScreen, owner: info[kCGWindowOwnerName as String] as? String, pid: ownerPID(info))
    }

    private static func number(_ info: [String: Any]) -> UInt32 {
        let raw = info[kCGWindowNumber as String]
        if let id = raw as? UInt32 { return id }
        if let id = raw as? Int, id >= 0 { return UInt32(id) }
        return (raw as? NSNumber)?.uint32Value ?? 0
    }

    private static func ownerPID(_ info: [String: Any]) -> pid_t? {
        let raw = info[kCGWindowOwnerPID as String]
        if let pid = raw as? pid_t { return pid }
        if let pid = raw as? Int { return pid_t(pid) }
        return (raw as? NSNumber).map { pid_t($0.int32Value) }
    }

    private static func layer(_ info: [String: Any]) -> Int {
        (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? (info[kCGWindowLayer as String] as? Int ?? 0)
    }

    private static func alpha(_ info: [String: Any]) -> Double {
        (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? (info[kCGWindowAlpha as String] as? Double ?? 1)
    }

    /// Set the system-wide timeout for this lookup, capped at `systemTimeout`, then put that
    /// value back. Passing 0 is refused: the popup and the divider keep 0.05.
    static func withMessagingTimeout<T>(_ timeout: Float, set: (Float) -> AXError, _ body: () -> T?) -> T? {
        let budget = min(timeout, systemTimeout)
        guard budget > 0, set(budget) == .success else { return nil }
        defer { _ = set(systemTimeout) }
        return body()
    }

    private static func elementUnderPointer(at point: CGPoint, timeout: Float) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        return withMessagingTimeout(timeout, set: { AXUIElementSetMessagingTimeout(system, $0) }) {
            var top: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &top) == .success else { return nil }
            return top
        }
    }

    private static func expired(_ deadline: TimeInterval) -> Bool {
        ProcessInfo.processInfo.systemUptime >= deadline
    }

    private static func remainingTimeout(until deadline: TimeInterval) -> Float? {
        let left = deadline - ProcessInfo.processInfo.systemUptime
        guard left > 0.001 else { return nil }
        return Float(left)
    }

    private static func arm(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
        guard let timeout = remainingTimeout(until: deadline) else { return false }
        return AXUIElementSetMessagingTimeout(element, min(timeout, systemTimeout)) == .success
    }

    /// Role, then subrole, then protected content. Each blocking read re-arms the remaining budget.
    /// The role is returned with the answer so the walk does not read it again.
    private static func protection(of element: AXUIElement, deadline: TimeInterval) -> Protection {
        let role = readAttribute(element, kAXRoleAttribute as String, deadline: deadline)
        let subrole = readAttribute(element, kAXSubroleAttribute as String, deadline: deadline)
        let content = readAttribute(element, "AXProtectedContent", deadline: deadline)
        if expired(deadline) { return .indeterminate }
        return interpretProtection(role: role, subrole: subrole, content: content)
    }

    private static func parent(of element: AXUIElement, deadline: TimeInterval) -> AXUIElement? {
        guard arm(element, deadline: deadline) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        if expired(deadline) { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func pidMatches(_ element: AXUIElement, _ pid: pid_t) -> Bool? {
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success else { return nil }
        return owner == pid
    }

    /// Re-arms, then copies. A copy that finishes past the deadline is unreadable.
    private static func readAttribute(_ element: AXUIElement, _ attribute: String, deadline: TimeInterval) -> AttributeRead {
        guard arm(element, deadline: deadline) else { return .unreadable }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if expired(deadline) { return .unreadable }
        if result == .attributeUnsupported || result == .noValue { return .missing }
        guard result == .success, let value else { return .unreadable }
        if let name = value as? String { return .text(name) }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return .flag((value as? Bool) == true) }
        return .unreadable
    }
}
