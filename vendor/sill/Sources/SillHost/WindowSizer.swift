import Foundation
import StreamProtocol
import AppKit
import ApplicationServices
import Carbon
import os
import ScreenCaptureKit

/// Milestone 3's fallback scaling: instead of a virtual display per device, resize the real window
/// through Accessibility so it fits the client's panel at the text scale the client asked for.
///
/// Main actor, like the coordinator that calls it. The AX calls are synchronous IPC into the target
/// app, so each app element *and* the matched window element get a short messaging timeout (a
/// timeout set on one element covers that element only, per AXUIElement.h): a hung app costs a
/// second per call, not the host.
@MainActor
final class WindowSizer {
    private static let log = Logger(subsystem: "dev.appshare.mac", category: "session")
    /// AX refuses everything while the host is untrusted; say so once, not on every viewport.
    private var warnedUntrusted = false

    /// How far apart (in points) the SCWindow's frame and an AX window's frame may be and still be
    /// the same window. Covers rounding between the two APIs, not a window that moved.
    private static let frameTolerance: CGFloat = 4

    /// What `resize` did, for the window's way back (WindowRestore, issue #57): the window's element,
    /// matched once, with the frame it had before this resize (`placement.originalFrame`), and the
    /// frame the app took (Accessibility's, read back: an app enforces a minimum, snaps to a grid).
    struct Fit {
        let placement: Placement
        let after: CGRect
        var before: CGRect { placement.originalFrame }
    }

    /// Resizes `window` to `size` in Mac points (top-left anchored), nudging it back onto its
    /// display if the new size would hang off the edge (WindowRestore.fit, the sequence). Returns what
    /// it did (`Fit`: the size the app actually took is `after.size`; apps enforce minimums and some
    /// snap to a grid; for a size that went unanswered, the frame it had, in case it takes the size
    /// later), or nil if Accessibility is off, the window cannot be found through AX, it is in full
    /// screen (left alone: nothing written, nothing to record), the app is opted out of matching
    /// the viewer (nothing written), or the app refused the size; a nudge made for a refused or
    /// unanswered size is put back at once.
    func resize(window: SCWindow, to size: CGSize) -> Fit? {
        guard ViewerResizePolicy.allowsViewerResize(bundleID: window.owningApplication?.bundleIdentifier) else { return nil }
        guard AXIsProcessTrusted() else {
            if !warnedUntrusted {
                warnedUntrusted = true
                print("Window sizing needs Accessibility permission (the same one input needs); leaving windows at their size.")
            }
            return nil
        }
        guard let pid = window.owningApplication?.processID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let ax = Self.axWindow(matching: window, in: app) else {
            print("Window sizing: no Accessibility window matches \"\(window.title ?? "")\"; not resizing.")
            return nil
        }
        return fit(ax, of: window, to: size)
    }

    /// `resize` on an element already matched to `window` (AppShare's one-window share passes the exact
    /// match `scopedElement` made, never a looser one). Same answers as `resize`.
    func fit(_ ax: AXUIElement, of window: SCWindow, to size: CGSize, exactIdentity: Bool = false,
             allowsRestore: (() -> Bool)? = nil) -> Fit? {
        guard ViewerResizePolicy.allowsViewerResize(bundleID: window.owningApplication?.bundleIdentifier) else { return nil }
        guard AXIsProcessTrusted(), let pid = window.owningApplication?.processID else { return nil }
        AXUIElementSetMessagingTimeout(ax, Self.restoreTimeout)
        // The frame before is read in the sequence: the AX frame is live; the SCWindow's (the fallback)
        // can be two seconds stale.
        let p = Placement(windowID: window.windowID, pid: pid, element: ax, originalFrame: .null,
                          appName: window.owningApplication?.applicationName ?? "?", title: window.title ?? "",
                          exactIdentity: exactIdentity, allowsRestore: allowsRestore)
        var windows = AXWindows(sizer: self)
        let result = Self.withEnhancedUISuspended(pid: pid) {
            WindowRestore.fit(p, to: size, fallback: Self.liveBounds(of: window.windowID) ?? window.frame, on: &windows)
        }
        switch result {
        case .fullScreen:
            print("Window sizing: \(windows.name(p)) is full screen; not resizing.")
            return nil
        case .refused(let code):
            print("Window sizing: AX refused the size (error \(code)).")
            return nil
        case .fitted(let before, let after, let timedOut):
            if timedOut { print("Window sizing: \(windows.name(p)) did not answer the size in time; if it takes it later, it still goes back.") }
            return Fit(placement: p.homed(at: before), after: after)
        }
    }

    /// Electron, Chromium, and Safari can silently ignore or clamp `AXPosition`/`AXSize` writes
    /// while `AXEnhancedUserInterface` is enabled. Temporarily suspend it around geometry writes
    /// and restore its prior value afterward (matching macOS window managers such as Rectangle).
    @discardableResult
    static func withEnhancedUISuspended<T>(pid: pid_t, restoreAfter: Bool = true, _ body: () -> T) -> T {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var raw: CFTypeRef?
        let wasEnhanced = AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &raw) == .success
            && (raw as? Bool) == true
        if wasEnhanced {
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        let result = body()
        if wasEnhanced && restoreAfter {
            _ = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        return result
    }

    /// WindowRestore's reads and writes through Accessibility (a fit, a fitted window's way back),
    /// on the element a placement holds. The window server says whether the window is still listed.
    ///
    /// Always re-arms the element's messaging timeout before each read/write: `ScopedAXAccess.prepare`
    /// shares the same matched `AXUIElement` reference during a scoped session and shortens its
    /// timeout to <= 25 ms, which would otherwise time out Electron/Chromium restore calls.
    @MainActor struct AXWindows: @MainActor WindowRestore.Access {
        let sizer: WindowSizer
        func frame(_ p: Placement) -> CGRect? {
            AXUIElementSetMessagingTimeout(p.element, WindowSizer.restoreTimeout)
            if let f = WindowSizer.frame(of: p.element) { return f }
            guard let live = WindowSizer.liveBounds(of: p.windowID) else { return nil }
            if p.exactIdentity { return live }   // a frame-only AX lookup can pick a scoped window's sibling
            if let fresh = WindowSizer.axWindow(pid: p.pid, frame: live) {
                AXUIElementSetMessagingTimeout(fresh, WindowSizer.restoreTimeout)
                if let f = WindowSizer.frame(of: fresh) { return f }
            }
            return live
        }
        func isFullScreen(_ p: Placement) -> Bool {
            AXUIElementSetMessagingTimeout(p.element, WindowSizer.restoreTimeout)
            return WindowSizer.isFullScreen(p.element)
        }
        func isListed(_ p: Placement) -> Bool { WindowSizer.liveBounds(of: p.windowID) != nil }
        func visibleArea(around r: CGRect) -> CGRect? { WindowSizer.visibleArea(around: r) }
        func setPosition(_ p: Placement, _ origin: CGPoint) -> WindowRestore.Write {
            AXUIElementSetMessagingTimeout(p.element, WindowSizer.restoreTimeout)
            return WindowSizer.write(WindowSizer.set(p.element, position: origin))
        }
        func setSize(_ p: Placement, _ size: CGSize) -> WindowRestore.Write {
            AXUIElementSetMessagingTimeout(p.element, WindowSizer.restoreTimeout)
            return WindowSizer.write(WindowSizer.set(p.element, size: size))
        }
        func put(_ p: Placement, at frame: CGRect) -> Bool { sizer.restore(p.homed(at: frame)) }
        func name(_ p: Placement) -> String { WindowRestore.name(app: p.appName, title: p.title) }
    }

    private static let restoreTimeout: Float = 1.5

    /// An Accessibility write's answer as WindowRestore takes it: cannotComplete is what a messaging
    /// timeout returns (a busy app, which may still apply the write).
    private static func write(_ e: AXError) -> WindowRestore.Write {
        switch e {
        case .success: return .done
        case .cannotComplete: return .timedOut
        default: return .refused(e.rawValue)
        }
    }

    // MARK: Placing a window on the virtual display (--virtual-display)

    /// A window the host has taken hold of through Accessibility, with where it came from. The
    /// element is resolved once, at placement time: matching by title/frame again after the move
    /// would fail (the frame changed) and the element stays valid as long as the window exists.
    struct Placement {
        let windowID: CGWindowID
        let pid: pid_t
        let element: AXUIElement
        /// Where the window was before the host touched it (CG global points).
        let originalFrame: CGRect
        let appName: String
        let title: String
        /// The element was proved with the scoped CG/AX identity check. Restore may reacquire only
        /// that same window. A same-frame sibling is not a substitute.
        var exactIdentity: Bool = false
        /// The host moved this window without writing its size. Restore must not write one either.
        var positionOnly: Bool = false
        /// An exact fallback fit must still belong to the launch and element that were fitted.
        var allowsRestore: (() -> Bool)? = nil

        /// The same window with `frame` as its way home: the virtual display staging a window Sill
        /// had fitted, and a fitted window going back (WindowRestore).
        func homed(at frame: CGRect) -> Placement {
            Placement(windowID: windowID, pid: pid, element: element, originalFrame: frame, appName: appName, title: title,
                      exactIdentity: exactIdentity, positionOnly: positionOnly, allowsRestore: allowsRestore)
        }
    }

    /// The Accessibility window of `pid` whose frame is `rect` (a stranger found on the virtual
    /// display through the window list), or nil.
    static func axWindow(pid: pid_t, frame rect: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let candidates = value as? [AXUIElement] else { return nil }
        for c in candidates { AXUIElementSetMessagingTimeout(c, 0.5) }
        return candidates.first { c in
            guard let f = frame(of: c) else { return false }
            return abs(f.minX - rect.minX) <= frameTolerance && abs(f.minY - rect.minY) <= frameTolerance
                && abs(f.width - rect.width) <= frameTolerance && abs(f.height - rect.height) <= frameTolerance
        }
    }

    /// The one Accessibility window whose frame is `rect`. Nil when none match or more than one does.
    static func uniqueAXWindow(pid: pid_t, frame rect: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let candidates = value as? [AXUIElement] else { return nil }
        let matches = candidates.filter { c in
            AXUIElementSetMessagingTimeout(c, 0.5)
            guard let f = frame(of: c) else { return false }
            return abs(f.minX - rect.minX) <= frameTolerance && abs(f.minY - rect.minY) <= frameTolerance
                && abs(f.width - rect.width) <= frameTolerance && abs(f.height - rect.height) <= frameTolerance
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Match both ends of an AX parent relationship to live window IDs by unambiguous frames.
    /// Embedded sheets ride with their window. A separately backed surface without a match in
    /// AXWindows (for example an app-wide panel or a transient popup) has no attachment proof here.
    static func stageWindowRelationships(to placement: Placement, candidates: Set<CGWindowID>,
                                         stageBounds: CGRect) -> (attached: Set<CGWindowID>, independent: [CGWindowID: AXUIElement]) {
        guard !candidates.isEmpty else { return ([], [:]) }
        let deadline = ContinuousClock.now + .milliseconds(80)
        let app = AXUIElementCreateApplication(placement.pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(app, kAXWindowsAttribute as CFString, 0, 17, &value) == .success,
              let windows = value as? [AXUIElement], windows.count <= 16 else { return ([], [:]) }
        var elements = [(element: AXUIElement, frame: CGRect)]()
        for element in windows {
            var pid: pid_t = 0
            guard ContinuousClock.now < deadline,
                  AXUIElementGetPid(element, &pid) == .success, pid == placement.pid else { return ([], [:]) }
            AXUIElementSetMessagingTimeout(element, 0.05)
            guard let frame = Self.frame(of: element) else { return ([], [:]) }
            elements.append((element, frame))
        }
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return ([], [:]) }
        var live = [(id: CGWindowID, frame: CGRect, onStage: Bool)]()
        for info in list where (info[kCGWindowOwnerPID as String] as? pid_t) == placement.pid {
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let raw = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return ([], [:]) }
            let onStage = (info[kCGWindowIsOnscreen as String] as? Bool) == true && frame.intersects(stageBounds)
            live.append((id, frame, onStage))
        }
        func exactElement(for window: (id: CGWindowID, frame: CGRect, onStage: Bool)) -> AXUIElement? {
            let matches = elements.filter { $0.frame == window.frame }
            let sameFrame = live.filter { $0.frame == window.frame }.map(\.id)
            guard HeadlessWindowPolicy.geometryWindowPick(selected: window.id, onScreen: window.onStage,
                                                           allSpacesIDs: sameFrame, axCount: matches.count) == .exact
            else { return nil }
            return matches.first?.element
        }
        guard let selected = live.first(where: { $0.id == placement.windowID }),
              let parent = exactElement(for: selected), CFEqual(parent, placement.element) else { return ([], [:]) }
        var attached: Set<CGWindowID> = []
        var independent: [CGWindowID: AXUIElement] = [:]
        for window in live where candidates.contains(window.id) {
            guard ContinuousClock.now < deadline else { break }
            guard let child = exactElement(for: window) else { continue }
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXParentAttribute as CFString, &raw) == .success,
                  ContinuousClock.now < deadline, let raw else { continue }
            if CFEqual(raw, parent) {
                attached.insert(window.id)
            } else if CFEqual(raw, app), Self.string(of: child, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                      ContinuousClock.now < deadline {
                var modal: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXModalAttribute as CFString, &modal) == .success,
                   (modal as? Bool) == false, ContinuousClock.now < deadline {
                    independent[window.id] = child
                }
            }
        }
        return (attached, independent)
    }

    /// A tab group shared by the two AX windows is positive continuity. The catalog's frame
    /// pairing alone cannot distinguish a native tab from an independent document.
    static func sharesNativeTabGroup(_ previous: AXUIElement, _ next: AXUIElement, pid: pid_t) -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(150)
        func group(in window: AXUIElement) -> AXUIElement? {
            var children: CFArray?
            guard ContinuousClock.now < deadline else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.05)
            defer { AXUIElementSetMessagingTimeout(window, 1.0) }
            guard AXUIElementCopyAttributeValues(window, kAXChildrenAttribute as CFString, 0, 17, &children) == .success,
                  let elements = children as? [AXUIElement], elements.count <= 16 else { return nil }
            var group: AXUIElement?
            for element in elements {
                var owner: pid_t = 0
                guard ContinuousClock.now < deadline, AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
                AXUIElementSetMessagingTimeout(element, 0.05)
                guard let role = Self.string(of: element, kAXRoleAttribute) else { return nil }
                guard role == (kAXTabGroupRole as String) else { continue }
                guard group == nil else { return nil }
                group = element
            }
            return ContinuousClock.now < deadline ? group : nil
        }
        guard !CFEqual(previous, next), let oldGroup = group(in: previous), let newGroup = group(in: next),
              CFEqual(oldGroup, newGroup) else { return false }
        var tabs: CFArray?
        return AXUIElementCopyAttributeValues(newGroup, kAXTabsAttribute as CFString, 0, 2, &tabs) == .success
            && (tabs as? [AXUIElement])?.count == 2 && ContinuousClock.now < deadline
    }

    /// Moves a window's top-left corner (CG global points).
    static func setPosition(_ element: AXUIElement, _ origin: CGPoint) -> AXError { set(element, position: origin) }

    /// A frame of `size` centred below the main display's menu bar: home for a window whose real
    /// home is unknown or was itself on a virtual display.
    static func homeFrame(size: CGSize) -> CGRect {
        let main = CGDisplayBounds(CGMainDisplayID())
        let menuBar: CGFloat = 33
        let w = min(size.width, main.width), h = min(size.height, main.height - menuBar)
        return CGRect(x: (main.midX - w / 2).rounded(), y: (main.minY + menuBar + (main.height - menuBar - h) / 2).rounded(), width: w, height: h)
    }

    /// What a window command came to, for the coordinator's "Window 123 close: …" line.
    enum CommandOutcome: Equatable {
        /// The app did it.
        case done
        /// No such window or button, or the app said no.
        case refused
        /// The app did not answer within the element's timeout (Close's button: 1 s): it is busy, or,
        /// for a close, asking about unsaved changes in an alert of its own. The command may still take
        /// effect.
        case noAnswer

        init(_ e: AXError) { self = e == .success ? .done : e == .cannotComplete ? .noAnswer : .refused }

        /// The words after "Window 123 close: ". Only a close asks about unsaved changes.
        func words(for action: WindowCommand.Action) -> String {
            switch (self, action) {
            case (.done, _): return "done"
            case (.refused, _): return "refused"
            case (.noAnswer, .close): return "no answer in time (the app is busy, or asking about unsaved changes); it may still act"
            case (.noAnswer, .minimize): return "no answer in time (the app is busy); it may still minimize the window"
            case (.noAnswer, .fullScreen): return "no answer in time (the app is busy); it may still take the window in or out of full screen"
            }
        }
    }

    /// Close, minimize or toggle full screen on a window, as its own traffic lights would. On the
    /// main actor, so every element here has a timeout.
    static func perform(_ action: WindowCommand.Action, element: AXUIElement,
                        allowsAction: () -> Bool = { true }) -> CommandOutcome {
        switch action {
        case .close:
            var button: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
                  let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return .refused }
            // The button is a new element, on the system's default timeout: an app whose close runs a
            // modal alert would hold the main actor that long.
            let press = button as! AXUIElement
            AXUIElementSetMessagingTimeout(press, 1.0)
            guard allowsAction() else { return .refused }
            return CommandOutcome(AXUIElementPerformAction(press, kAXPressAction as CFString))
        case .minimize:
            guard allowsAction() else { return .refused }
            return CommandOutcome(AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue))
        case .fullScreen:
            let leaving = isFullScreen(element)
            guard allowsAction() else { return .refused }
            return CommandOutcome(AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, leaving ? kCFBooleanFalse : kCFBooleanTrue))
        }
    }

    /// `perform` for a window known only by its ScreenCaptureKit description.
    func perform(_ action: WindowCommand.Action, on window: SCWindow) -> CommandOutcome {
        guard AXIsProcessTrusted(), let pid = window.owningApplication?.processID else { return .refused }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let ax = Self.axWindow(matching: window, in: app) else { return .refused }
        return Self.perform(action, element: ax)
    }

    /// Whether the window is in a full-screen Space (the AXFullScreen attribute AppKit windows expose).
    static func isFullScreen(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    /// Makes an app window its app's main and key window (Accessibility), so a click into it acts
    /// instead of merely focusing it. Cheap: two attribute writes on an element already matched.
    static func makeKey(_ element: AXUIElement, allowsAction: () -> Bool = { true }) {
        guard allowsAction() else { return }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard allowsAction() else { return }
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    typealias Focus = CatalogWindows.Focus<AXUIElement>

    static func focusedWindow(pid: pid_t) -> Focus? {
        guard AXIsProcessTrusted(), let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return nil
        }
        guard frontmostPID == pid else { return .notFrontmost }
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.12) == .success else { return nil }
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        if result == .noValue { return .noWindow }
        guard result == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return .window(focused as! AXUIElement)
    }

    static func isFocused(_ element: AXUIElement, pid: pid_t) -> Bool {
        guard case .window(let focused)? = focusedWindow(pid: pid) else { return false }
        return CFEqual(focused, element)
    }

    /// A pick or a direct tap can focus the exact window already matched to the share.
    static func focusPickedWindow(_ element: AXUIElement, app: NSRunningApplication, allowsAction: () -> Bool) {
        func canFocus() -> Bool { allowsAction() && !IsSecureEventInputEnabled() && AXIsProcessTrusted() }
        var owner: pid_t = 0
        guard canFocus(), !app.isTerminated, AXUIElementGetPid(element, &owner) == .success,
              owner == app.processIdentifier else { return }
        if !app.isActive {
            let target = AXUIElementCreateApplication(owner)
            let axOK = AXUIElementSetMessagingTimeout(target, 0.12) == .success && canFocus()
                && AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
            if !axOK || !app.isActive {
                guard canFocus() else { return }
                _ = app.activate()
            }
        }
        guard canFocus() else { return }
        AXUIElementSetMessagingTimeout(element, 0.12)
        _ = raise(element)
        makeKey(element, allowsAction: canFocus)
    }

    /// Brings a window to the front of its app's windows (Accessibility raise; activating the app
    /// is the coordinator's job). Regular path only: when a pick brings the window forward, and
    /// when another window covers the spot the device clicked or scrolled (otherwise the event
    /// lands on the cover, and a covered window stops repainting anyway).
    static func raise(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    /// The AX element of a window known only by its ScreenCaptureKit description, for `raise` and
    /// `makeKey`. Matched once for both: each match (see `axWindow`) is synchronous IPC into the
    /// app, a second when it hangs. Nil if Accessibility is off or no window matches.
    func element(for window: SCWindow) -> AXUIElement? {
        guard AXIsProcessTrusted(), let pid = window.owningApplication?.processID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        return Self.axWindow(matching: window, in: app)
    }

    /// Whether Accessibility says this window is minimized (#390's wait reason). Matched as
    /// `element(for:)` matches it, by title or frame, so it also answers while the window is off
    /// screen. Nil when Accessibility is off, no window matches, or the app does not answer: the
    /// caller then names no minimized reason rather than guess.
    static func isMinimized(_ window: SCWindow) -> Bool? {
        guard AXIsProcessTrusted(), let pid = window.owningApplication?.processID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let ax = axWindow(matching: window, in: app) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXMinimizedAttribute as CFString, &value) == .success else { return nil }
        return (value as? Bool) == true
    }

    /// Scope the AX element to the CG window's owner and live frame. Untitled bundled windows need
    /// a sole CG and AX candidate at that frame. Chrome, Mail and Activity Monitor can decorate AX titles.
    func scopedElement(for window: SCWindow, onMissingCGTitle: () -> Void = {}) -> AXUIElement? {
        guard let pid = window.owningApplication?.processID else { return nil }
        return Self.scopedElement(windowID: window.windowID, pid: pid, title: window.title ?? "", bounds: window.frame,
                                  onMissingCGTitle: onMissingCGTitle)
    }

    static func scopedElement(windowID: CGWindowID, pid: pid_t, title _: String?, bounds: CGRect,
                              onMissingCGTitle: () -> Void = {}) -> AXUIElement? {
        func windowsAtFrame(_ options: CGWindowListOption) -> [[String: Any]]? {
            let windows = CGWindowListCopyWindowInfo([options, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]]
            return windows?.filter {
                guard ($0[kCGWindowOwnerPID as String] as? pid_t) == pid,
                      ($0[kCGWindowLayer as String] as? Int) == 0,
                      let values = $0[kCGWindowBounds as String] as? NSDictionary else { return false }
                return CGRect(dictionaryRepresentation: values as CFDictionary) == bounds
            }
        }
        guard AXIsProcessTrusted(), liveBounds(of: windowID) == bounds,
              let overlapping = windowsAtFrame(.optionOnScreenOnly) else { return nil }
        guard let selected = overlapping.firstIndex(where: {
            ($0[kCGWindowNumber as String] as? CGWindowID) == windowID
        }) else { return nil }
        let liveTitle = (overlapping[selected][kCGWindowName as String] as? String) ?? ""
        // A cached title is not a live title. An empty live title takes the geometry proof or refuses.
        let title = liveTitle
        let byGeometry = liveTitle.isEmpty
        if !byGeometry, overlapping.count > 1 {
            // Same-frame windows need a title on the selected CG entry and on every competing entry.
            var missingTitle = false
            for (index, candidate) in overlapping.enumerated() {
                let isSelected = index == selected
                guard let id = candidate[kCGWindowNumber as String] as? CGWindowID,
                      (id == windowID) == isSelected else { return nil }
                guard let name = candidate[kCGWindowName as String] as? String, !name.isEmpty else {
                    missingTitle = true
                    continue
                }
                guard (name == title) == isSelected else { return nil }
            }
            if missingTitle {
                onMissingCGTitle()
                return nil
            }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], (1...16).contains(windows.count) else { return nil }
        var match: AXUIElement?
        var sameFrame = [(element: AXUIElement, title: String)]()
        for candidate in windows {
            AXUIElementSetMessagingTimeout(candidate, 0.12)
            var owner: pid_t = 0
            guard AXUIElementGetPid(candidate, &owner) == .success, owner == pid,
                  let role = Self.string(of: candidate, kAXRoleAttribute) else { return nil }
            guard role == (kAXWindowRole as String) else { continue }
            guard let frame = Self.frame(of: candidate) else { return nil }
            guard frame == bounds else { continue }
            if byGeometry {
                sameFrame.append((candidate, ""))
                continue
            }
            guard let name = Self.string(of: candidate, kAXTitleAttribute) else { return nil }
            sameFrame.append((candidate, name))
            guard name == title else { continue }
            guard match == nil else { return nil }
            match = candidate
        }
        let process = NSRunningApplication(processIdentifier: pid)
        let bundleID = process?.bundleIdentifier
        if byGeometry {
            let all = windowsAtFrame(.optionAll)
            let ids = all?.compactMap { $0[kCGWindowNumber as String] as? CGWindowID } ?? []
            let selectedInfo = all?.first { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID }
            let onScreen = (selectedInfo?[kCGWindowIsOnscreen as String] as? Bool) == true
            let pick = HeadlessWindowPolicy.geometryWindowPick(selected: windowID, onScreen: onScreen,
                                                               allSpacesIDs: ids, axCount: sameFrame.count)
            guard all != nil, pick == .exact,
                  let matched = ScopedPopupClick.uniqueWindow(
                    bundleID: bundleID, windowID: windowID,
                    sameFrameIDs: all?.map { $0[kCGWindowNumber as String] as? CGWindowID } ?? [],
                    candidates: sameFrame.map(\.element)) else {
                if HeadlessWindowPolicy.missingTitleRetries(pick: all == nil ? .absent : pick) { onMissingCGTitle() }
                return nil
            }
            return matched
        }
        if !liveTitle.isEmpty {
            let seen = (windowsAtFrame(.optionAll) ?? []).map { info in
                let id = (info[kCGWindowNumber as String] as? CGWindowID) ?? 0
                return HeadlessWindowPolicy.SeenWindow(
                    id: id,
                    title: (info[kCGWindowName as String] as? String) ?? "",
                    onScreen: (info[kCGWindowIsOnscreen as String] as? Bool) == true)
            }
            guard HeadlessWindowPolicy.liveWindowPick(selected: windowID, liveTitle: liveTitle, sameFrame: seen) == .exact
            else { return nil }
        }
        guard bundleID == "com.google.Chrome" || bundleID == "com.apple.mail" || bundleID == "com.apple.ActivityMonitor"
        else { return match }
        guard let process, !process.isTerminated, !process.isHidden,
              (overlapping[selected][kCGWindowName as String] as? String) == title,
              let all = windowsAtFrame(.optionAll),
              let live = all.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID }),
              (live[kCGWindowIsOnscreen as String] as? Bool) == true,
              (live[kCGWindowName as String] as? String) == title else { return nil }
        let appName = process.localizedName
        guard bundleID == "com.apple.mail" || appName?.isEmpty == false else { return nil }

        // A literal AX match can be a different window's decorated title. Check all same-frame
        // CG siblings, including other Spaces, and the other AX candidates before using it.
        if let match {
            var foundSelected = false
            for sibling in all {
                guard let id = sibling[kCGWindowNumber as String] as? CGWindowID else { return nil }
                if id == windowID {
                    guard !foundSelected else { return nil }
                    foundSelected = true
                    continue
                }
                guard let siblingTitle = sibling[kCGWindowName as String] as? String, !siblingTitle.isEmpty else {
                    onMissingCGTitle()
                    return nil
                }
                guard siblingTitle != title,
                      !Self.matchesDecoratedTitle(title, captureTitle: siblingTitle, bundleID: bundleID, appName: appName)
                else { return nil }
            }
            guard !sameFrame.contains(where: {
                Self.matchesDecoratedTitle($0.title, captureTitle: title, bundleID: bundleID, appName: appName)
            }), Self.frame(of: match) == bounds, Self.string(of: match, kAXTitleAttribute) == title else { return nil }
            return match
        }

        guard overlapping.count == 1, all.count == 1, sameFrame.count == 1, let candidate = sameFrame.first,
              Self.matchesDecoratedTitle(candidate.title, captureTitle: title, bundleID: bundleID, appName: appName),
              Self.string(of: candidate.element, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String)
        else { return nil }
        var minimized: CFTypeRef?
        guard AXUIElementCopyAttributeValue(candidate.element, kAXMinimizedAttribute as CFString, &minimized) == .success,
              (minimized as? Bool) == false,
              Self.frame(of: candidate.element) == bounds,
              Self.string(of: candidate.element, kAXTitleAttribute) == candidate.title else { return nil }
        return candidate.element
    }

    /// Mirror focus can tolerate API rounding and decorated AX titles only when geometry identifies
    /// one live normal window across Spaces and one standard AX window of that owner.
    static func mirrorElement(windowID: CGWindowID, pid: pid_t, bounds: CGRect,
                              allowsAction: () -> Bool) -> AXUIElement? {
        let access = ScopedAXAccess()
        guard AXIsProcessTrusted(), allowsAction(), let process = NSRunningApplication(processIdentifier: pid),
              !process.isTerminated, !process.isHidden, let bundleID = process.bundleIdentifier,
              let before = mirrorWindowRows(windowID: windowID, pid: pid, bounds: bounds),
              let selected = before.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }),
              let windows = access.read(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement],
              (1...64).contains(windows.count) else { return nil }
        var matches: [(element: AXUIElement, title: String?)] = []
        for window in windows {
            var owner: pid_t = 0
            guard access.prepare(window), AXUIElementGetPid(window, &owner) == .success, owner == pid,
                  let role = access.read(window, kAXRoleAttribute) as? String else { return nil }
            guard role == (kAXWindowRole as String) else { continue }
            guard let subrole = access.read(window, kAXSubroleAttribute) as? String,
                  let frame = access.frame(of: window) else { return nil }
            guard subrole == (kAXStandardWindowSubrole as String), mirrorFramesMatch(frame, bounds) else { continue }
            guard let minimized = access.read(window, kAXMinimizedAttribute) as? Bool, !minimized else { return nil }
            matches.append((window, access.read(window, kAXTitleAttribute) as? String))
        }
        guard access.hasTime, allowsAction(), !process.isTerminated, !process.isHidden,
              let after = mirrorWindowRows(windowID: windowID, pid: pid, bounds: bounds),
              NSDictionary(dictionary: ["rows": before]).isEqual(to: ["rows": after]) else { return nil }
        let ids = after.compactMap { $0[kCGWindowNumber as String] as? UInt32 }
        let title = selected[kCGWindowName as String] as? String ?? ""
        let matched: AXUIElement?
        if HeadlessWindowPolicy.geometryWindowPick(selected: windowID, onScreen: true,
                                                   allSpacesIDs: ids, axCount: matches.count) == .exact {
            matched = ScopedPopupClick.uniqueWindow(bundleID: bundleID, windowID: windowID,
                                                    sameFrameIDs: ids.map(Optional.some),
                                                    candidates: matches.map(\.element))
        } else {
            guard !title.isEmpty,
                  after.allSatisfy({ row in
                      guard let id = row[kCGWindowNumber as String] as? UInt32,
                            let name = row[kCGWindowName as String] as? String, !name.isEmpty else { return false }
                      return (id == windowID) == (name == title)
                  }), matches.allSatisfy({ $0.title != nil }) else { return nil }
            let exact = matches.filter { $0.title == title }
            matched = exact.count == 1 ? exact.first?.element : nil
        }
        guard let matched, access.hasTime,
              mirrorElementIsCurrent(matched, windowID: windowID, pid: pid, bounds: bounds,
                                      access: access, allowsAction: allowsAction) else { return nil }
        return matched
    }

    static func mirrorFramesMatch(_ first: CGRect, _ second: CGRect) -> Bool {
        guard !first.isEmpty, !second.isEmpty, !first.isInfinite, !second.isInfinite,
              !first.isNull, !second.isNull else { return false }
        return abs(first.minX - second.minX) <= 1 && abs(first.minY - second.minY) <= 1
            && abs(first.width - second.width) <= 1 && abs(first.height - second.height) <= 1
    }

    /// Revalidate an element already resolved for this exact window without enumerating AX windows.
    static func mirrorElementIsCurrent(_ element: AXUIElement, windowID: CGWindowID, pid: pid_t,
                                       bounds: CGRect, access: ScopedAXAccess = ScopedAXAccess(),
                                       allowsAction: () -> Bool) -> Bool {
        var owner: pid_t = 0
        guard AXIsProcessTrusted(), allowsAction(), access.prepare(element),
              AXUIElementGetPid(element, &owner) == .success, owner == pid,
              access.read(element, kAXRoleAttribute) as? String == (kAXWindowRole as String),
              access.read(element, kAXSubroleAttribute) as? String == (kAXStandardWindowSubrole as String),
              access.read(element, kAXMinimizedAttribute) as? Bool == false,
              let frame = access.frame(of: element), mirrorFramesMatch(frame, bounds),
              let rows = mirrorWindowRows(windowID: windowID, pid: pid, bounds: bounds, matching: frame),
              let selected = rows.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }) else { return false }
        if rows.count > 1 {
            guard let title = selected[kCGWindowName as String] as? String, !title.isEmpty,
                  access.read(element, kAXTitleAttribute) as? String == title,
                  rows.allSatisfy({ row in
                      guard let id = row[kCGWindowNumber as String] as? UInt32,
                            let name = row[kCGWindowName as String] as? String, !name.isEmpty else { return false }
                      return (id == windowID) == (name == title)
                  }) else { return false }
        }
        return access.hasTime && allowsAction()
    }

    private static func mirrorWindowRows(windowID: CGWindowID, pid: pid_t, bounds: CGRect,
                                         matching frameToMatch: CGRect? = nil) -> [[String: Any]]? {
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]],
              let selected = rows.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }),
              (selected[kCGWindowOwnerPID as String] as? pid_t) == pid,
              (selected[kCGWindowLayer as String] as? Int) == 0,
              selected[kCGWindowIsOnscreen as String] as? Bool == true,
              let raw = selected[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation: raw as CFDictionary) == bounds else { return nil }
        var matching: [[String: Any]] = []
        for row in rows where (row[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (row[kCGWindowLayer as String] as? Int) == 0 {
            guard let id = row[kCGWindowNumber as String] as? UInt32,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return nil }
            guard mirrorFramesMatch(frame, frameToMatch ?? bounds) else { continue }
            matching.append([
                kCGWindowNumber as String: id,
                kCGWindowOwnerPID as String: pid,
                kCGWindowName as String: row[kCGWindowName as String] as? String ?? "",
                kCGWindowBounds as String: raw,
                kCGWindowIsOnscreen as String: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
            ])
        }
        return matching.sorted { ($0[kCGWindowNumber as String] as? UInt32 ?? 0) < ($1[kCGWindowNumber as String] as? UInt32 ?? 0) }
    }

    static func matchesDecoratedTitle(_ axTitle: String, captureTitle: String, bundleID: String?, appName: String?) -> Bool {
        guard !captureTitle.isEmpty else { return false }
        switch bundleID {
        case "com.google.Chrome":
            guard let appName, !appName.isEmpty else { return false }
            let prefix = "\(captureTitle) - \(appName)"
            let profilePrefix = prefix + " - "
            return axTitle == prefix || hasTitleContext(after: profilePrefix, in: axTitle)
        case "com.apple.mail":
            return hasTitleContext(after: captureTitle + " – ", in: axTitle)
        case "com.apple.ActivityMonitor":
            return captureTitle == appName && hasTitleContext(after: captureTitle + " – ", in: axTitle)
        default:
            return false
        }
    }

    private static func hasTitleContext(after prefix: String, in title: String) -> Bool {
        title.hasPrefix(prefix) && title.dropFirst(prefix.count).first?.isWhitespace == false
    }

    /// Resolves `window` to its AX element and records its current frame, without moving it.
    /// Nil if Accessibility is off or the window cannot be matched (see `axWindow`).
    func placement(for window: SCWindow, uniqueFrame: Bool = false) -> Placement? {
        guard AXIsProcessTrusted() else {
            if !warnedUntrusted {
                warnedUntrusted = true
                print("Window sizing needs Accessibility permission (the same one input needs); leaving windows at their size.")
            }
            return nil
        }
        guard let pid = window.owningApplication?.processID else { return nil }
        if uniqueFrame {
            let live = Self.liveBounds(of: window.windowID) ?? window.frame
            guard let ax = Self.scopedElement(windowID: window.windowID, pid: pid, title: window.title, bounds: live) else {
                print("Window placement: no exact Accessibility window matches \"\(window.title ?? "")\"; not moving it.")
                return nil
            }
            AXUIElementSetMessagingTimeout(ax, 1.0)
            let original = Self.frame(of: ax) ?? live
            return Placement(windowID: window.windowID, pid: pid, element: ax, originalFrame: original,
                             appName: window.owningApplication?.applicationName ?? "?", title: window.title ?? "",
                             exactIdentity: true)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let ax = Self.axWindow(matching: window, in: app) else {
            print("Window placement: no Accessibility window matches \"\(window.title ?? "")\"; not moving it.")
            return nil
        }
        // Every later move/restore (and the atexit emergency restore) goes through this element.
        AXUIElementSetMessagingTimeout(ax, 1.0)
        // The AX frame is live; the SCWindow's can be two seconds stale (the catalog's poll).
        let original = Self.frame(of: ax) ?? Self.liveBounds(of: window.windowID) ?? window.frame
        return Placement(windowID: window.windowID, pid: pid, element: ax, originalFrame: original,
                         appName: window.owningApplication?.applicationName ?? "?", title: window.title ?? "")
    }

    /// Moves and resizes the window to `frame`, wherever that is: no on-screen clamping here, the
    /// destination is off the real displays by design. Position, size, position: an app that
    /// clamps the size may shift the origin (the probe's order). Returns the first AX error.
    @discardableResult
    func move(_ p: Placement, to frame: CGRect, positionOnly: Bool = false,
              allowsWrite: () -> Bool = { true }) -> AXError {
        AXUIElementSetMessagingTimeout(p.element, Self.restoreTimeout)
        var first = AXError.success
        func note(_ e: AXError) { if first == .success, e != .success { first = e } }
        guard allowsWrite() else { return .cannotComplete }
        note(Self.set(p.element, position: frame.origin))
        if !positionOnly {
            guard allowsWrite() else { return .cannotComplete }
            note(Self.set(p.element, size: frame.size))
        }
        guard allowsWrite() else { return .cannotComplete }
        note(Self.set(p.element, position: frame.origin))
        return first
    }

    func retrySize(_ p: Placement, to size: CGSize) {
        _ = Self.set(p.element, size: size)
    }

    /// Puts the window back where `placement(for:)` found it. True when it is back, or there is
    /// nothing left to restore (window closed, app quit). Never leaves a live window off every
    /// real display: if its original display has gone meanwhile, it is nudged onto the main one.
    @discardableResult
    func restore(_ p: Placement) -> Bool {
        let cgBefore = Self.liveBounds(of: p.windowID)
        if let allowsRestore = p.allowsRestore {
            guard cgBefore != nil else { return true }
            guard allowsRestore() else { return false }
        }
        var active = p
        let err = Self.withEnhancedUISuspended(pid: p.pid, restoreAfter: false) { () -> AXError in
            var e = move(active, to: active.originalFrame, positionOnly: p.positionOnly)
            if e == .invalidUIElement || e == .cannotComplete {
                guard let live = Self.liveBounds(of: p.windowID) else { return .success }
                let fresh: AXUIElement?
                if p.exactIdentity {
                    fresh = Self.scopedElement(windowID: p.windowID, pid: p.pid, title: p.title, bounds: live)
                } else {
                    fresh = Self.axWindow(pid: p.pid, frame: live)
                }
                if let fresh, p.allowsRestore == nil || CFEqual(fresh, p.element) {
                    active = Placement(windowID: p.windowID, pid: p.pid, element: fresh,
                                       originalFrame: p.originalFrame, appName: p.appName, title: p.title,
                                       exactIdentity: p.exactIdentity, positionOnly: p.positionOnly, allowsRestore: p.allowsRestore)
                    e = move(active, to: active.originalFrame, positionOnly: p.positionOnly)
                }
            }
            // Electron/Chromium windows can clamp an expanding size against the current origin on the
            // first pass or apply size asynchronously; verify read-back and apply one clean follow-up.
            if e == .success,
               let after = Self.frame(of: active.element),
               !WindowRestore.same(after, active.originalFrame) {
                _ = Self.set(active.element, position: active.originalFrame.origin)
                if HeadlessWindowPolicy.restoreWritesSize(positionOnly: p.positionOnly) {
                    _ = Self.set(active.element, size: active.originalFrame.size)
                }
                _ = Self.set(active.element, position: active.originalFrame.origin)
            }
            return e
        }
        let axAfter = Self.frame(of: active.element)
        let cgAfter = Self.liveBounds(of: p.windowID)
        Self.log.notice("restore.apply win=\(p.windowID) err=\(err.rawValue) target=\(WindowRestore.text(p.originalFrame), privacy: .public) cgBefore=\(cgBefore.map(WindowRestore.text) ?? "nil", privacy: .public) axAfter=\(axAfter.map(WindowRestore.text) ?? "nil", privacy: .public) cgAfter=\(cgAfter.map(WindowRestore.text) ?? "nil", privacy: .public)")
        if let live = cgAfter, !Self.onAnyScreen(live),
           let area = Self.visibleArea(around: CGDisplayBounds(CGMainDisplayID())) {
            // The original display was unplugged while the window was away: keep it reachable.
            let origin = WindowRestore.keep(live, in: area)
            _ = Self.set(active.element, position: origin)
            print("Window placement: \(p.appName)'s original display is gone; moved it onto the main display at \(Int(origin.x)),\(Int(origin.y)).")
        }
        return err == .success
    }

    /// AXError for the log.
    nonisolated static func axErrorName(_ e: AXError) -> String {
        switch e {
        case .success: return "success"
        case .apiDisabled: return "apiDisabled (Accessibility not granted)"
        case .cannotComplete: return "cannotComplete"
        case .attributeUnsupported: return "attributeUnsupported"
        case .illegalArgument: return "illegalArgument"
        case .invalidUIElement: return "invalidUIElement"
        case .notImplemented: return "notImplemented"
        case .failure: return "failure"
        default: return "AXError \(e.rawValue)"
        }
    }

    /// Does `rect` touch any display NSScreen knows (CG coordinates)? The virtual display counts
    /// while it exists, which is what `restore` wants: a stale read of the window still on it is
    /// not "off every screen".
    private static func onAnyScreen(_ rect: CGRect) -> Bool {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return true }
        return NSScreen.screens.contains { screen in
            let f = screen.frame
            return CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height).intersects(rect)
        }
    }

    // MARK: Finding the AX window

    /// There is no public way to go from a CGWindowID to its AXUIElement (`_AXUIElementGetWindow`
    /// is private), so match on what both APIs can see:
    ///
    /// 1. Title. If exactly one of the app's AX windows has the SCWindow's title, that is it — the
    ///    title is live on both sides, while the SCWindow's frame can be two seconds stale.
    /// 2. Frame. With several windows sharing the title ("Untitled", or a browser's two windows on
    ///    the same page) or none matching (an empty title, or it changed since the catalog polled),
    ///    pick the one whose origin and size are within a few points of the window's live bounds,
    ///    among the title matches if there were any, else among all of the app's windows.
    /// 3. Otherwise nil: resizing the wrong window is worse than not resizing.
    private static func axWindow(matching window: SCWindow, in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let candidates = value as? [AXUIElement], !candidates.isEmpty else { return nil }
        // The timeout on `app` does not carry over to its windows: a busy app would otherwise hold
        // the main thread for the ~1.5 s default per candidate.
        for c in candidates { AXUIElementSetMessagingTimeout(c, 0.5) }

        let title = window.title ?? ""
        let titled = title.isEmpty ? [] : candidates.filter { string(of: $0, kAXTitleAttribute) == title }
        if titled.count == 1 { return titled[0] }

        let bounds = liveBounds(of: window.windowID) ?? window.frame
        let pool = titled.isEmpty ? candidates : titled
        return pool.first { candidate in
            guard let f = frame(of: candidate) else { return false }
            return abs(f.minX - bounds.minX) <= frameTolerance && abs(f.minY - bounds.minY) <= frameTolerance
                && abs(f.width - bounds.width) <= frameTolerance && abs(f.height - bounds.height) <= frameTolerance
        }
    }

    /// The window server's current bounds (CG global, top-left origin — the same space AX uses).
    static func liveBounds(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    // MARK: Staying on screen

    /// The active displays' frames (CG global points, the virtual display's while it exists), for
    /// telling a full-screen window from its listed frame (WindowRestore.coversDisplay).
    static func displayFrames() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// The visible frame (menu bar and Dock excluded) of the display holding most of `rect`, in
    /// CG global coordinates. NSScreen is bottom-left based on the primary display; flip it. Also
    /// the area a moved window's way back is kept in (StreamCoordinator.restoreFits).
    static func visibleArea(around rect: CGRect) -> CGRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let areas = NSScreen.screens.map { screen -> CGRect in
            let v = screen.visibleFrame
            return CGRect(x: v.minX, y: primaryHeight - v.maxY, width: v.width, height: v.height)
        }
        let overlap = { (area: CGRect) -> CGFloat in
            let i = area.intersection(rect)
            return i.isNull ? 0 : i.width * i.height
        }
        return areas.max { overlap($0) < overlap($1) }
    }

    // MARK: AX attribute plumbing

    private static func string(of element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func position(of element: AXUIElement) -> CGPoint? {
        var point = CGPoint.zero
        guard let value = axValue(of: element, kAXPositionAttribute),
              AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        var size = CGSize.zero
        guard let value = axValue(of: element, kAXSizeAttribute),
              AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    /// The window's AX frame (CG global points). It reads a move as soon as the app accepted it,
    /// before the window list shows it (VirtualStage's settle loop and eviction scan rely on that).
    static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = position(of: element), let size = size(of: element) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func axValue(of element: AXUIElement, _ attribute: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    private static func set(_ element: AXUIElement, position: CGPoint) -> AXError {
        var point = position
        guard let value = AXValueCreate(.cgPoint, &point) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    private static func set(_ element: AXUIElement, size: CGSize) -> AXError {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }
}
