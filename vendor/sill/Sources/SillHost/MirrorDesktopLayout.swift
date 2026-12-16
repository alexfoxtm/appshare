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
        let shareable: Bool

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
            shareable = (row[kCGWindowAlpha as String] as? Double ?? 0) > 0
                && (sharing == CGWindowSharingType.readOnly.rawValue || sharing == CGWindowSharingType.readWrite.rawValue)
        }
    }

    private final class Home {
        let placement: WindowSizer.Placement
        let launch: WindowOwnerLaunch
        let source: Screen
        let space: UInt64
        let target: Screen
        let targetSpace: UInt64
        var pending: (space: UInt64, until: ContinuousClock.Instant)?

        init(_ placement: WindowSizer.Placement, launch: WindowOwnerLaunch, source: Screen, space: UInt64,
             target: Screen, targetSpace: UInt64) {
            self.placement = placement
            self.launch = launch
            self.source = source
            self.space = space
            self.target = target
            self.targetSpace = targetSpace
        }
    }

    private var homes: [Home] = []
    private var started = false
    private var stopped = false
    private(set) var movedCount = 0

    // The coordinator restores on failure. A gather resuming after Stop no longer owns any moves.
    func gather(to bounds: CGRect, allowed: @escaping (pid_t) -> Bool) async -> Bool {
        guard !started, !stopped, !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let active = VirtualDesktopMode.activeDisplays(),
              let id = active.first(where: { CGDisplayBounds($0) == bounds }), id != CGMainDisplayID(),
              CGDisplayVendorNumber(id) == DesktopDisplays.sillVendor,
              CGDisplayModelNumber(id) == DesktopDisplays.desktopProduct, let target = Screen(id),
              let area = VirtualStage.usableArea(of: id), !area.isEmpty, bounds.contains(area),
              let topology = MirrorSpaces.snapshot(display: id, composed: false),
              let targetSpace = UInt64(topology.selected.current), MirrorWindowSpaces.userSpace(targetSpace),
              MirrorWindowSpaces.canMove,
              let windows = Self.windows() else { return false }
        let index = MirrorWindowSpaces.Index()
        let hidden = Dictionary(grouping: windows.filter { !$0.visible && $0.shareable }, by: \.pid)
        started = true
        let sources = DisplayHardware.readOnline().compactMap(Screen.init).filter { $0.id != id }
        let otherDisplays = active.subtracting(sources.map(\.id)).subtracting([id])
        func reserved(_ window: Window) -> Bool { otherDisplays.contains { CGDisplayBounds($0).intersects(window.frame) } }
        let excluded = Set(windows.filter(reserved).map(\.pid))
        func current() -> Bool {
            !stopped && !Task.isCancelled && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
                && Screen(id) == target && VirtualDesktopMode.activeDisplays() == active
                && MirrorSpaces.snapshot(display: id, composed: false) == topology
        }
        for window in windows.reversed() where window.shareable && window.pid != WindowCatalog.ownPID {
            await Task.yield()
            guard current() else { return false }
            let pid = window.pid
            guard !excluded.contains(pid), allowed(pid),
                  let source = sources.first(where: { $0.bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) }),
                  !WindowRestore.coversDisplay(window.frame, [source.bounds]),
                  let desk = topology.others.first(where: { $0.display == source.id }),
                  let origin = MirrorWindowSpaces.space(of: window.id), desk.ids.contains(String(origin)),
                  window.visible == (String(origin) == desk.current),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  !app.isHidden, let bundle = app.bundleIdentifier, let launch = WindowOwnerLaunch(app: app) else { continue }
            func permitted() -> Bool {
                guard current(), allowed(pid), !app.isHidden, launch.matches(app), Screen(source.id) == source else { return false }
                if !otherDisplays.isEmpty {
                    guard let live = Self.windows(), !live.contains(where: { $0.pid == pid && reserved($0) }) else { return false }
                }
                return true
            }
            guard let element = await index.element(id: window.id, pid: pid,
                hidden: Set(hidden[pid, default: []].map(\.id)), allowed: permitted) else { continue }
            var access = ScopedAXAccess()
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
            let home = Home(placement, launch: launch, source: source, space: origin,
                            target: target, targetSpace: targetSpace)
            var recorded = false
            func canWrite() -> Bool {
                guard permitted(), let live = Self.liveWindow(placement), live.shareable,
                      let space = MirrorWindowSpaces.space(of: window.id),
                      space == origin || (recorded && space == targetSpace),
                      let now = Self.normalFrame(element, pid: pid, access: access),
                      recorded || (live.visible == window.visible && now == frame &&
                                   WindowSizer.mirrorFramesMatch(live.frame, frame)),
                      permitted(), access.prepare(element),
                      MirrorWindowSpaces.matches(element, id: window.id, pid: pid) else { return false }
                if !recorded {
                    homes.append(home)
                    recorded = true
                }
                return true
            }

            // Bring an inactive desktop's window directly to the selected Space, without
            // showing the desktop. Shrink first so it cannot spill onto an adjacent display.
            var ready = true
            if !window.visible {
                let smaller = CGRect(origin: frame.origin, size: destination.size)
                ready = (positionOnly || Self.place(element, from: frame, to: smaller, access: access, allowed: canWrite))
                    && MirrorWindowSpaces.submit(window.id, from: origin, to: targetSpace, allowed: canWrite)
                if ready {
                    let deadline = ContinuousClock.now + .milliseconds(1500)
                    home.pending = (targetSpace, deadline)
                    while current(), ContinuousClock.now < deadline {
                        if MirrorWindowSpaces.space(of: window.id) == targetSpace {
                            home.pending = nil
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(35))
                    }
                    guard current() else { return false }
                    ready = home.pending == nil
                    access = ScopedAXAccess()
                }
            }
            let result: Bool
            if ready, let actual = access.frame(of: element) {
                result = Self.place(element, from: actual, to: destination, access: access, allowed: canWrite)
            } else {
                result = false
            }
            guard recorded else { continue }
            // The AX change can precede the window server's update. Count only visible transfers.
            func arrived() -> Bool {
                guard let live = Self.liveWindow(placement), live.visible, live.shareable, bounds.contains(live.frame),
                      MirrorWindowSpaces.space(of: window.id) == targetSpace,
                      MirrorWindowSpaces.matches(element, id: window.id, pid: pid),
                      let placed = access.frame(of: element) else { return false }
                return WindowSizer.mirrorFramesMatch(live.frame, placed)
            }
            if result, permitted(), !arrived() {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard current() else { return false }
            if result, permitted(), arrived() {
                movedCount += 1
            } else if restore(home) {
                homes.removeLast()
            }
        }
        guard current() else { return false }
        return true
    }

    @discardableResult
    func restore(until deadline: ContinuousClock.Instant? = nil) -> Bool {
        stopped = true
        homes = homes.filter { home in
            if let deadline, ContinuousClock.now >= deadline { return true }
            return !restore(home)
        }
        movedCount = 0
        return homes.isEmpty
    }

    private func restore(_ home: Home) -> Bool {
        let placement = home.placement
        guard let originalApp = NSRunningApplication(processIdentifier: placement.pid),
              home.launch.matches(originalApp) else { return true }
        let access = ScopedAXAccess(deadline: ProcessInfo.processInfo.systemUptime + 0.2)
        let element = placement.element
        var role: CFTypeRef?
        guard AXIsProcessTrusted(), access.prepare(element) else { return false }
        let status = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if status == .invalidUIElement { return true }
        guard status == .success, let topology = MirrorSpaces.snapshot(display: home.source.id, composed: false),
              topology.selected.ids.contains(String(home.space)), MirrorWindowSpaces.userSpace(home.space),
              let space = MirrorWindowSpaces.space(of: placement.windowID) else { return false }
        // Stop can race a submitted move. A read of the old Space before settlement is
        // insufficient to forget the home. Keep it for the coordinator's pending retry.
        if let pending = home.pending, pending.space != space, ContinuousClock.now < pending.until { return false }
        home.pending = nil
        func survives() -> Bool {
            guard AXIsProcessTrusted(), Screen(home.source.id) == home.source,
                  let app = NSRunningApplication(processIdentifier: placement.pid), home.launch.matches(app),
                  Self.liveWindow(placement) != nil, access.prepare(element),
                  MirrorWindowSpaces.matches(element, id: placement.windowID, pid: placement.pid),
                  let now = MirrorSpaces.snapshot(display: home.source.id, composed: false),
                  now.selected.ids.contains(String(home.space)), MirrorWindowSpaces.userSpace(home.space),
                  let membership = MirrorWindowSpaces.space(of: placement.windowID) else { return false }
            if membership == home.space { return true }
            if membership == home.targetSpace {
                return Screen(home.target.id) == home.target &&
                    now.others.contains { $0.display == home.target.id && $0.ids.contains(String(membership)) }
            }
            // The OS can return a window to the source's current Space on virtual display loss.
            return now.selected.current == String(membership) && Screen(home.target.id) == nil
        }
        guard survives(), let frame = Self.normalFrame(element, pid: placement.pid, access: access, restoring: true)
        else { return false }
        if space != home.space {
            guard MirrorWindowSpaces.submit(placement.windowID, from: space, to: home.space, allowed: survives)
            else { return false }
            home.pending = (home.space, ContinuousClock.now + .milliseconds(1500))
            return false
        }
        let original = placement.originalFrame
        func atHome() -> Bool {
            survives() && MirrorWindowSpaces.space(of: placement.windowID) == home.space && access.prepare(element)
        }
        guard frame == original || Self.place(element, from: frame, to: original, access: access, allowed: atHome),
              atHome(), let live = Self.liveWindow(placement), WindowSizer.mirrorFramesMatch(live.frame, original),
              access.frame(of: element) == original else { return false }
        return true
    }

    // Adapted from Rememoru 0.2.0 AXWindow.setFrame (Unlicense, revision
    // 2d3ca08cb2164d20a42ebbef7d2d925ef207ca0b). Repeat position after any app size clamp.
    private static func place(_ element: AXUIElement, from: CGRect, to: CGRect, access: ScopedAXAccess,
                              allowed: () -> Bool) -> Bool {
        func write(_ attribute: String, _ value: AXValue?) -> Bool {
            guard let value, allowed(), access.prepare(element) else { return false }
            return AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success
        }
        var size = to.size
        var point = to.origin
        let dimensions = AXValueCreate(.cgSize, &size)
        let position = AXValueCreate(.cgPoint, &point)
        if from.size != to.size {
            guard write(kAXSizeAttribute, dimensions), let sized = access.frame(of: element),
                  sized.width <= to.width, sized.height <= to.height else { return false }
        }
        guard write(kAXPositionAttribute, position) else { return false }
        if from.size != to.size {
            guard write(kAXSizeAttribute, dimensions), write(kAXPositionAttribute, position) else { return false }
        }
        guard let actual = access.frame(of: element) else { return false }
        return WindowSizer.mirrorFramesMatch(to, actual)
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
