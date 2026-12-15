import AppKit
import ApplicationServices
import Carbon.HIToolbox
import StreamProtocol

/// Owned by one matched display selection. Stop may interrupt gather at any yield.
@MainActor
final class MirrorDesktopLayout {
    private struct Screen: Equatable {
        let id: CGDirectDisplayID
        let uuid: String
        let bounds: CGRect

        init?(_ id: CGDirectDisplayID) {
            guard id != 0, CGDisplayIsActive(id) != 0, CGDisplayIsOnline(id) != 0,
                  CGDisplayIsInMirrorSet(id) == 0, let uuid = WindowCatalog.displayUUID(id) else { return nil }
            self.id = id
            self.uuid = uuid
            bounds = CGDisplayBounds(id)
        }
    }

    private struct Window {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
        let visible: Bool

        init?(_ row: [String: Any]) {
            guard let id = row[kCGWindowNumber as String] as? UInt32, id != 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: data), frame.width >= 40, frame.height >= 40,
                  !frame.isInfinite, frame.origin.x.isFinite, frame.origin.y.isFinite else { return nil }
            self.id = id
            self.pid = pid
            self.frame = frame
            let sharing = row[kCGWindowSharingState as String] as? UInt32
            visible = row[kCGWindowIsOnscreen as String] as? Bool == true
                && (row[kCGWindowAlpha as String] as? Double ?? 0) > 0
                && (sharing == CGWindowSharingType.readOnly.rawValue || sharing == CGWindowSharingType.readWrite.rawValue)
        }
    }

    private struct Home {
        let placement: WindowSizer.Placement
        let launch: WindowOwnerLaunch
        let source: Screen
    }

    private let sizer = WindowSizer()
    private var homes: [Home] = []
    private var started = false
    private var stopped = false
    private(set) var movedCount = 0

    func gather(to bounds: CGRect, allowed: @escaping (pid_t) -> Bool) async -> Bool {
        guard !started, !stopped, !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let active = VirtualDesktopMode.activeDisplays(),
              let id = active.first(where: { CGDisplayBounds($0) == bounds }), id != CGMainDisplayID(),
              CGDisplayVendorNumber(id) == DesktopDisplays.sillVendor,
              CGDisplayModelNumber(id) == DesktopDisplays.desktopProduct, let target = Screen(id),
              let area = VirtualStage.usableArea(of: id), !area.isEmpty, bounds.contains(area),
              let windows = Self.windows() else { return false }
        started = true
        let sources = DisplayHardware.readOnline().compactMap(Screen.init).filter { $0.id != id }
        let otherDisplays = active.subtracting(sources.map(\.id)).subtracting([id])
        func reserved(_ window: Window) -> Bool { otherDisplays.contains { CGDisplayBounds($0).intersects(window.frame) } }
        let excluded = Set(windows.filter(reserved).map(\.pid))
        func current() -> Bool {
            !stopped && !Task.isCancelled && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
                && Screen(id) == target && VirtualDesktopMode.activeDisplays() == active
        }
        for window in windows.reversed() where window.visible && window.pid != WindowCatalog.ownPID {
            await Task.yield()
            guard current() else { restore(); return false }
            let pid = window.pid
            guard !excluded.contains(pid), allowed(pid),
                  let source = sources.first(where: { $0.bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) }),
                  !WindowRestore.coversDisplay(window.frame, [source.bounds]),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  !app.isHidden, let bundle = app.bundleIdentifier, let launch = WindowOwnerLaunch(app: app) else { continue }
            func permitted() -> Bool {
                guard current(), allowed(pid), !app.isHidden, launch.matches(app), Screen(source.id) == source else { return false }
                if !otherDisplays.isEmpty {
                    guard let live = Self.windows(), !live.contains(where: { $0.pid == pid && reserved($0) }) else { return false }
                }
                return true
            }
            guard let element = WindowSizer.mirrorElement(windowID: window.id, pid: pid, bounds: window.frame,
                                                          allowsAction: permitted) else { continue }
            let access = ScopedAXAccess()
            guard let frame = Self.normalFrame(element, pid: pid, access: access),
                  WindowSizer.mirrorFramesMatch(frame, window.frame),
                  ScopedAXAccess.settable(element, kAXPositionAttribute, prepare: access.prepare) == true else { continue }
            if let field = access.read(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
               CFGetTypeID(field) == AXUIElementGetTypeID(),
               access.read(field as! AXUIElement, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole { continue }
            let destination = VirtualDesktopMode.placed(frame, from: source.bounds, to: area)
            let positionOnly = destination.size == frame.size
            guard positionOnly || (ViewerResizePolicy.allowsViewerResize(bundleID: bundle)
                && ScopedAXAccess.settable(element, kAXSizeAttribute, prepare: access.prepare) == true) else { continue }
            let placement = WindowSizer.Placement(windowID: window.id, pid: pid, element: element,
                                                  originalFrame: frame, appName: "", title: "", exactIdentity: true)
            let home = Home(placement: placement, launch: launch, source: source)
            var recorded = false
            func canWrite() -> Bool {
                guard permitted(), let live = Self.liveWindow(placement), live.visible,
                      let now = Self.normalFrame(element, pid: pid, access: access),
                      recorded || (now == frame && WindowSizer.mirrorFramesMatch(live.frame, frame)),
                      permitted(), access.prepare(element) else { return false }
                if !recorded {
                    homes.append(home)
                    recorded = true
                }
                return true
            }
            // WindowSizer writes position first. Shrink at home if the intermediate frame
            // could otherwise overlap another viewer's display.
            let intermediate = CGRect(origin: destination.origin, size: frame.size)
            let prefit = otherDisplays.contains { CGDisplayBounds($0).intersects(intermediate) }
            let result: AXError
            if prefit {
                let smaller = CGRect(origin: frame.origin, size: destination.size)
                if sizer.move(placement, to: smaller, allowsWrite: canWrite) == .success,
                   access.frame(of: element)?.size == destination.size {
                    result = sizer.move(placement, to: destination, positionOnly: true, allowsWrite: canWrite)
                } else {
                    result = .cannotComplete
                }
            } else {
                result = sizer.move(placement, to: destination, positionOnly: positionOnly, allowsWrite: canWrite)
            }
            guard recorded else { continue }
            // The AX change can precede the window server's update. Count only visible transfers.
            func arrived() -> Bool {
                guard let live = Self.liveWindow(placement), live.visible, bounds.contains(live.frame),
                      let placed = access.frame(of: element) else { return false }
                return WindowSizer.mirrorFramesMatch(live.frame, placed)
            }
            if result == .success, permitted(), !arrived() {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard current() else { restore(); return false }
            if result == .success, permitted(), arrived() {
                movedCount += 1
            } else if restore(home) {
                homes.removeLast()
            }
        }
        guard current() else { restore(); return false }
        return true
    }

    @discardableResult
    func restore() -> Bool {
        stopped = true
        homes = homes.filter { !restore($0) }
        movedCount = 0
        return homes.isEmpty
    }

    private func restore(_ home: Home) -> Bool {
        let placement = home.placement
        guard let originalApp = NSRunningApplication(processIdentifier: placement.pid),
              home.launch.matches(originalApp) else { return true }
        let access = ScopedAXAccess(deadline: ProcessInfo.processInfo.systemUptime + 0.2)
        func survives() -> Bool {
            guard AXIsProcessTrusted(), Screen(home.source.id) == home.source,
                  let app = NSRunningApplication(processIdentifier: placement.pid), home.launch.matches(app),
                  Self.liveWindow(placement) != nil else { return false }
            return access.prepare(placement.element)
        }
        // Cleanup outlives control. Never look up a replacement by name, title or frame.
        guard survives(), let frame = Self.normalFrame(placement.element, pid: placement.pid, access: access, restoring: true)
        else { return false }
        let original = placement.originalFrame
        if frame == original { return true }
        return sizer.move(placement, to: original, positionOnly: frame.size == original.size,
                          allowsWrite: survives) == .success && access.frame(of: placement.element) == original
    }

    private static func normalFrame(_ element: AXUIElement, pid: pid_t, access: ScopedAXAccess, restoring: Bool = false) -> CGRect? {
        var owner: pid_t = 0
        guard access.prepare(element), AXUIElementGetPid(element, &owner) == .success, owner == pid,
              access.read(element, kAXRoleAttribute) as? String == kAXWindowRole,
              access.read(element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              restoring || access.read(element, kAXMinimizedAttribute) as? Bool == false,
              access.read(element, kAXModalAttribute) as? Bool != true,
              access.prepare(element), !WindowSizer.isFullScreen(element) else { return nil }
        return access.frame(of: element)
    }

    private static func windows() -> [Window]? {
        let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return rows?.compactMap(Window.init)
    }

    private static func liveWindow(_ placement: WindowSizer.Placement) -> Window? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, placement.windowID) as? [[String: Any]],
              let row = rows.first, let live = Window(row), live.id == placement.windowID,
              live.pid == placement.pid else { return nil }
        return live
    }
}
