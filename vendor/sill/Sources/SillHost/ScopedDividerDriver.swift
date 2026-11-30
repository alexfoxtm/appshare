import AppKit
import ApplicationServices
import StreamProtocol

/// Where a divider drag's pointer steps go. The live sink moves the Mac's visible pointer and posts each step to the
/// shared app's process alone; a fixture passes its own to record them.
@MainActor
protocol ScopedDividerMouseSink: AnyObject {
    /// Moves the visible pointer to `point` (screen points, top-left origin).
    func warp(to point: CGPoint)
    func post(_ step: ScopedDividerStroke.Step)
}

/// What must hold before and during every pointer step. The live one asks the window server, Accessibility and the
/// HID system; a fixture may pass its own.
@MainActor
protocol ScopedDividerEnvironment: AnyObject {
    /// The shared app is the frontmost app.
    func frontmost() -> Bool
    /// The shared window is on screen and nothing above it covers `corridor`.
    func uncovered(_ corridor: CGRect) -> Bool
    /// A system-wide Accessibility hit at `point` is exactly `splitter` (no other app or panel over it).
    func hits(_ point: CGPoint, splitter: AXUIElement) -> Bool
    /// Someone used the Mac's own mouse, trackpad or keyboard after `since` (system uptime).
    func localInput(since: TimeInterval) -> Bool
    /// The visible pointer is still where the drag put it.
    func pointer(at point: CGPoint) -> Bool
}

/// AppShare: the live drag of the shared Claude window's left-sidebar divider (`WindowList.scopedDivider`, kind 205).
/// Claude ignores Accessibility writes and decrements on its AXSplitter but follows a mouse drag, so this posts a
/// normal left down, drags and up, foreground, with the pointer visibly on the divider: only at a point proved to hit
/// the verified splitter, only while the shared app is frontmost and nothing covers the drag's line, every step
/// clamped to the divider's range and the window, and released at once on any doubt. No other input, no other
/// target, no general pointer mode.
@MainActor
final class ScopedDividerDriver {
    /// The one app this is offered for. Chosen by the coordinator; a fixture builds a driver directly.
    static let claudeBundleID = "com.anthropic.claudefordesktop"

    private let window: AXUIElement
    private let app: AXUIElement
    private let pid: pid_t
    private let sink: ScopedDividerMouseSink
    private let environment: ScopedDividerEnvironment
    /// A fixture's divider, validated by it: no discovery, no re-measuring.
    private let pinned: Bool
    private(set) var frame: CGRect

    private var splitter: AXUIElement?
    /// The element the divider sizes, kept so a re-measure reads one frame instead of scanning siblings.
    private var sidebarElement: AXUIElement?
    /// Re-measures of the known divider that failed in a row; a few (a slow app) keep its token, more forget it.
    private var misses = 0
    private var geometry: ScopedDividerRules.Geometry?
    private var measuredAt: TimeInterval = 0
    private(set) var published: ScopedDivider?
    private var search: Search?
    private var searchAgainAt: TimeInterval = 0

    private var stroke = ScopedDividerStroke()
    private var held: CGPoint?
    private var strokeBegan: TimeInterval = 0
    private var strokeAllows: (() -> Bool)?
    private var watchdog: Task<Void, Never>?
    /// Runs after the drag's gate and immediately before a pointer warp or post. Default does nothing.
    private let beforePointer: () -> Void

    init(window: AXUIElement, pid: pid_t, windowID: CGWindowID, frame: CGRect,
         sink: ScopedDividerMouseSink? = nil, environment: ScopedDividerEnvironment? = nil,
         beforePointer: @escaping () -> Void = {}, onPointerWarp: @escaping () -> Void = {}) {
        self.window = window
        self.pid = pid
        self.frame = frame
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        self.app = app
        // A fixture's sink never moves this Mac's pointer, so it does not renew a hidden one.
        self.sink = sink ?? LiveDividerSink(pid: pid, windowID: windowID, onPointerWarp: onPointerWarp)
        self.environment = environment ?? LiveDividerEnvironment(pid: pid, windowID: windowID)
        self.beforePointer = beforePointer
        pinned = false
    }

    /// Test seam for a disposable native fixture: a divider the fixture already validated (`ScopedDividerRules.verified`)
    /// in its own window, its mouse sink, and optionally its environment. Nil for geometry that does not verify.
    init?(fixtureWindow window: AXUIElement, pid: pid_t, windowID: CGWindowID, splitter: AXUIElement,
          validated geometry: ScopedDividerRules.Geometry, sink: ScopedDividerMouseSink,
          environment: ScopedDividerEnvironment? = nil, beforePointer: @escaping () -> Void = {}) {
        guard ScopedDividerRules.verified(geometry) else { return nil }
        self.window = window
        self.pid = pid
        self.frame = geometry.window
        self.app = AXUIElementCreateApplication(pid)
        self.sink = sink
        self.environment = environment ?? LiveDividerEnvironment(pid: pid, windowID: windowID)
        self.beforePointer = beforePointer
        pinned = true
        self.splitter = splitter
        publish(geometry, now: ProcessInfo.processInfo.systemUptime)
    }

    /// The descriptor for the list: only while measured fresh for the current frame.
    func descriptor(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> ScopedDivider? {
        guard let geometry, let published, geometry.window == frame,
              stroke.active != nil || now - measuredAt <= ScopedDividerRules.freshness else { return nil }
        return published
    }

    // MARK: Discovery and measuring (bounded; never during a stroke)

    /// One tick of the share's watch: re-measures the known divider, or spends a bounded slice looking for one.
    /// `enabled` false (the recipient cannot use it) drops it. Returns whether the published descriptor changed.
    func refresh(enabled: Bool, allowsAction: () -> Bool) -> Bool {
        let before = descriptor()
        let now = ProcessInfo.processInfo.systemUptime
        guard enabled, allowsAction() else {
            stop()
            return before != nil
        }
        guard stroke.active == nil else { return false }
        if pinned {
            if geometry?.window == frame { measuredAt = now }
            return descriptor() != before
        }
        let access = ScopedAXAccess()
        if let known = splitter {
            if let measured = measure(known, grab: geometry?.grab, sidebar: sidebarElement, access: access) {
                sidebarElement = measured.sidebar
                misses = 0
                publish(measured.geometry, now: now)
            } else {
                misses += 1
                if misses >= 3 { forget() }   // meanwhile the measurement ages out of `descriptor()`
            }
        }
        if splitter == nil, now >= searchAgainAt {
            if search == nil { search = Search(root: window) }
            var adopted: AXUIElement?
            if let found = search?.advance(budget: 0.02, pid: pid, access: ScopedAXAccess(), verify: { candidate in
                guard let measured = self.measure(candidate, grab: nil, sidebar: nil, access: ScopedAXAccess()) else { return nil }
                adopted = measured.sidebar
                return measured.geometry
            }) {
                splitter = found.splitter
                sidebarElement = adopted
                misses = 0
                publish(found.geometry, now: now)
                search = nil
            } else if search?.exhausted == true {
                search = nil
                searchAgainAt = now + 5
            }
        }
        return descriptor() != before
    }

    /// AppShare refitted the window: any stroke is released and the divider is measured again before it is offered.
    func rebind(frame: CGRect) {
        abortStroke()
        guard frame != self.frame else { return }
        self.frame = frame
        if !pinned { geometry = nil }
        published = nil
        searchAgainAt = 0
    }

    private func forget() {
        splitter = nil
        sidebarElement = nil
        misses = 0
        geometry = nil
        published = nil
    }

    /// The token is fixed for this grant and frame: it rotates only when there was none (the first measurement, or
    /// after a refit or a lost divider), never because a drag moved the divider; the rectangle follows the measurement.
    private func publish(_ measured: ScopedDividerRules.Geometry, now: TimeInterval) {
        let rect = ScopedDividerRules.normalized(measured)
        let token = published?.token ?? UUID().uuidString.lowercased()
        published = ScopedDivider(token: token, x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        geometry = measured
        measuredAt = now
    }

    /// The splitter measured now, proved to descend from the shared window, with its sidebar and a point where an
    /// Accessibility hit in the app returns exactly it (the bar's middle can hit a generic group, so rows from the top
    /// are tried); nil unless the whole verifies.
    private func measure(_ splitter: AXUIElement, grab known: CGPoint?, sidebar knownSidebar: AXUIElement?,
                         access: ScopedAXAccess) -> (geometry: ScopedDividerRules.Geometry, sidebar: AXUIElement)? {
        guard frame.width > 0, frame.height > 0,
              Self.string(splitter, kAXRoleAttribute, access) == kAXSplitterRole,
              access.path(from: splitter, through: window, pid: pid) != nil else { return nil }
        if let orientation = Self.string(splitter, kAXOrientationAttribute, access),
           orientation != kAXVerticalOrientationValue { return nil }
        guard let divider = Self.frame(of: splitter, access),
              let value = Self.number(splitter, kAXValueAttribute, access),
              let low = Self.number(splitter, kAXMinValueAttribute, access),
              let high = Self.number(splitter, kAXMaxValueAttribute, access),
              let sidebar = knownSidebar.flatMap({ sidebarFrame($0, divider: divider, value: value, access: access) })
                ?? sidebar(beside: splitter, divider: divider, value: value, access: access) else { return nil }
        var candidates: [CGPoint] = []
        if let known, divider.contains(known) { candidates.append(known) }
        var row = divider.minY + 1
        while row < divider.maxY - 1, candidates.count < 40 {
            candidates.append(CGPoint(x: divider.midX.rounded(.down), y: row))
            row += row < divider.minY + 30 ? 3 : 16
        }
        for point in candidates {
            guard access.hasTime else { return nil }
            var hit: AXUIElement?
            guard access.prepare(app),
                  AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
                  let hit, CFEqual(hit, splitter) else { continue }
            let geometry = ScopedDividerRules.Geometry(window: frame, divider: divider, grab: point, value: value,
                                                       minValue: low, maxValue: high, sidebar: sidebar.frame)
            return ScopedDividerRules.verified(geometry) ? (geometry, sidebar.element) : nil
        }
        return nil
    }

    /// The element the divider sizes: among the splitter's siblings and its parent's, one from the window's left edge
    /// to the bar, `value` wide.
    private func sidebar(beside splitter: AXUIElement, divider: CGRect, value: Double,
                         access: ScopedAXAccess) -> (element: AXUIElement, frame: CGRect)? {
        var level: AXUIElement? = access.element(splitter, kAXParentAttribute)
        for _ in 0..<2 {
            guard let parent = level, access.hasTime else { return nil }
            for child in Self.children(parent, limit: 64, access) where !CFEqual(child, splitter) {
                guard access.hasTime else { return nil }
                if let found = sidebarFrame(child, divider: divider, value: value, access: access) { return found }
            }
            level = access.element(parent, kAXParentAttribute)
        }
        return nil
    }

    private func sidebarFrame(_ element: AXUIElement, divider: CGRect, value: Double,
                              access: ScopedAXAccess) -> (element: AXUIElement, frame: CGRect)? {
        guard let rect = Self.frame(of: element, access),
              abs(Double(rect.width) - value) <= ScopedDividerRules.tolerance,
              abs(Double(rect.maxX - divider.midX)) <= ScopedDividerRules.tolerance,
              abs(Double(rect.minX - frame.minX)) <= ScopedDividerRules.tolerance else { return nil }
        return (element, rect)
    }

    // MARK: Strokes (kind 205)

    /// One step from the share's recipient. A `begin` is taken only for the published token, with the divider measured
    /// again now (the anchor within it), the app frontmost, the drag's line uncovered, the splitter itself under the
    /// grab point system-wide, and the Mac's own input idle.
    @discardableResult
    func receive(_ drag: ScopedDividerDrag, allowsAction: @escaping () -> Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        var fresh: ScopedDividerRules.Geometry?
        // A new finger-down while another stroke is open (its `end` lost): that one is released before anything else.
        if drag.phase == .begin, drag.isValid, let open = stroke.active, open.stroke != drag.stroke { abortStroke() }
        if drag.phase == .begin, drag.isValid, let published = descriptor(now: now), drag.token == published.token,
           stroke.active?.stroke != drag.stroke, allowsAction(), let splitter {
            let measured = pinned ? geometry
                : measure(splitter, grab: geometry?.grab, sidebar: sidebarElement, access: ScopedAXAccess())?.geometry
            if let measured, measured.window == frame {
                // The anchor is judged against the divider where it is now (the stroke's own descriptor below), so a
                // list still in flight after the last drag moved it does not refuse the next one.
                if !pinned { publish(measured, now: now) }
                if environment.frontmost(), environment.uncovered(ScopedDividerRules.corridor(measured)),
                   environment.hits(measured.grab, splitter: splitter), !environment.localInput(since: now - 0.5) {
                    fresh = measured
                }
            }
        }
        let steps = stroke.receive(drag, descriptor: descriptor(now: now), geometry: fresh, now: now)
        if drag.phase == .begin, fresh != nil, stroke.active?.stroke == drag.stroke {
            strokeBegan = now
            strokeAllows = allowsAction
            startWatchdog()
        }
        perform(steps)
        if stroke.active == nil { endStroke() }
        return !steps.isEmpty
    }

    /// Posts the steps, each only while everything still holds; on the first doubt the button is released and the
    /// stroke ends. A release always goes.
    private func perform(_ steps: [ScopedDividerStroke.Step]) {
        for step in steps {
            switch step {
            case .down(let point):
                guard holds(), let splitter, environment.hits(point, splitter: splitter) else { return abortStroke() }
                beforePointer()
                sink.warp(to: point)
                sink.post(step)
                held = point
            case .drag(let point):
                guard held != nil, holds(), let last = held, environment.pointer(at: last) else { return abortStroke() }
                beforePointer()
                sink.warp(to: point)
                sink.post(step)
                held = point
            case .up(let point):
                guard held != nil else { continue }
                beforePointer()
                sink.post(.up(point))
                held = nil
            }
        }
    }

    private func holds() -> Bool {
        guard let allows = strokeAllows, allows(), let geometry = stroke.active?.geometry ?? self.geometry,
              geometry.window == frame else { return false }
        return environment.frontmost() && environment.uncovered(ScopedDividerRules.corridor(geometry))
            && !environment.localInput(since: strokeBegan)
    }

    /// Releases a held button where the pointer is (never moving it again) and ends the stroke.
    func abortStroke() {
        _ = stroke.abort(restore: false)
        if let point = held {
            beforePointer()
            sink.post(.up(point))
            held = nil
        }
        endStroke()
    }

    /// The share ended (stop, disconnect, lock, switch, takeover): release, and offer nothing.
    func stop() {
        abortStroke()
        search = nil
        if !pinned { forget() } else { published = nil }
    }

    private func endStroke() {
        guard stroke.active == nil else { return }
        strokeAllows = nil
        watchdog?.cancel()
        watchdog = nil
    }

    /// While a stroke is open: a lost `end`, a lock, a refit, focus moving, a cover or the Mac's own pointer or keys
    /// release it within a tenth of a second, even when no step comes.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.stroke.active != nil else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if self.stroke.expired(now: now) || !self.holds()
                    || (self.held.map { !self.environment.pointer(at: $0) } ?? false) {
                    print("Divider: released the drag (\(self.stroke.expired(now: now) ? "no step from the device" : "the Mac or the window changed")).")
                    self.abortStroke()
                    return
                }
            }
        }
    }

    // MARK: Accessibility reads

    private static func read(_ node: AXUIElement, _ attribute: String, _ access: ScopedAXAccess) -> CFTypeRef? {
        var value: CFTypeRef?
        guard access.prepare(node), AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ node: AXUIElement, _ attribute: String, _ access: ScopedAXAccess) -> String? {
        read(node, attribute, access) as? String
    }

    private static func number(_ node: AXUIElement, _ attribute: String, _ access: ScopedAXAccess) -> Double? {
        guard let value = read(node, attribute, access), CFGetTypeID(value) == CFNumberGetTypeID(),
              let number = (value as? NSNumber)?.doubleValue, number.isFinite else { return nil }
        return number
    }

    static func frame(of node: AXUIElement, _ access: ScopedAXAccess) -> CGRect? {
        guard let p = read(node, kAXPositionAttribute, access), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = read(node, kAXSizeAttribute, access), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size),
              origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func children(_ node: AXUIElement, limit: Int, _ access: ScopedAXAccess) -> [AXUIElement] {
        var count = 0
        guard access.prepare(node),
              AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count) == .success,
              count > 0, access.prepare(node) else { return [] }
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, min(count, limit), &values) == .success,
              let items = values as? [AnyObject] else { return [] }
        return items.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
    }

    /// A breadth-first look for the splitter, resumable across ticks: a small slice per tick, a cap on nodes, depth and
    /// children, and no descent into elements that hold no layout.
    @MainActor
    private final class Search {
        private var queue: [(element: AXUIElement, depth: Int)]
        private var head = 0
        private var visited = 0
        private(set) var exhausted = false
        static let maxNodes = 8_000
        static let maxDepth = 40
        static let maxChildren = 256
        static let leaves: Set<String> = [kAXStaticTextRole, kAXImageRole, kAXButtonRole, kAXTextFieldRole, kAXTextAreaRole,
                                          kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
                                          kAXMenuItemRole, kAXMenuBarRole, kAXMenuRole, "AXLink", "AXHeading",
                                          kAXScrollBarRole, kAXSliderRole, kAXIncrementorRole, kAXComboBoxRole]

        init(root: AXUIElement) { queue = [(root, 0)] }

        func advance(budget: TimeInterval, pid: pid_t, access: ScopedAXAccess,
                     verify: (AXUIElement) -> ScopedDividerRules.Geometry?) -> (splitter: AXUIElement, geometry: ScopedDividerRules.Geometry)? {
            let deadline = ProcessInfo.processInfo.systemUptime + budget
            while head < queue.count, visited < Self.maxNodes, ProcessInfo.processInfo.systemUptime < deadline, access.hasTime {
                let (element, depth) = queue[head]
                head += 1
                visited += 1
                guard let role = ScopedDividerDriver.string(element, kAXRoleAttribute, access) else { continue }
                if role == kAXSplitterRole {
                    if let geometry = verify(element) { return (element, geometry) }
                    continue
                }
                guard depth < Self.maxDepth, !Self.leaves.contains(role) else { continue }
                for child in ScopedDividerDriver.children(element, limit: Self.maxChildren, access) {
                    queue.append((child, depth + 1))
                }
                if head > 4_096 {   // keep the queue's memory to what is still ahead
                    queue.removeFirst(head)
                    head = 0
                }
            }
            if head >= queue.count || visited >= Self.maxNodes { exhausted = true }
            return nil
        }
    }
}

/// The live pointer: the visible pointer moved (warped, the pointer and mouse kept associated so the Mac's own mouse
/// is never frozen), and each step posted to the shared app's process only, addressed to the shared window.
@MainActor
final class LiveDividerSink: ScopedDividerMouseSink {
    private let pid: pid_t
    private let windowID: CGWindowID
    private let source = CGEventSource(stateID: .privateState)
    private var last: CGPoint?
    /// Schedules the darkening's hide-again. Empty unless the coordinator is hiding the pointer.
    private let onPointerWarp: () -> Void

    init(pid: pid_t, windowID: CGWindowID, onPointerWarp: @escaping () -> Void = {}) {
        self.pid = pid
        self.windowID = windowID
        self.onPointerWarp = onPointerWarp
    }

    func warp(to point: CGPoint) {
        // Move first. The renewal is scheduled from here and runs on a later turn, after `post`.
        ScopedDividerPointer.warpThenRenew {
            CGWarpMouseCursorPosition(point)
            CGAssociateMouseAndMouseCursorPosition(1)
        } renew: {
            onPointerWarp()
        }
    }

    func post(_ step: ScopedDividerStroke.Step) {
        let (type, point): (CGEventType, CGPoint)
        switch step {
        case .down(let p): (type, point) = (.leftMouseDown, p)
        case .drag(let p): (type, point) = (.leftMouseDragged, p)
        case .up(let p): (type, point) = (.leftMouseUp, p)
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        if type == .leftMouseDragged, let last {
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - last.x).rounded()))
        }
        last = type == .leftMouseUp ? nil : point
        event.postToPid(pid)
    }
}

/// The live checks: the window server's order, the system-wide Accessibility hit, the HID system's idle times and the
/// pointer's own position.
@MainActor
final class LiveDividerEnvironment: ScopedDividerEnvironment {
    private let pid: pid_t
    private let windowID: CGWindowID
    private let systemWide = AXUIElementCreateSystemWide()

    init(pid: pid_t, windowID: CGWindowID) {
        self.pid = pid
        self.windowID = windowID
        AXUIElementSetMessagingTimeout(systemWide, 0.05)
    }

    func frontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func uncovered(_ corridor: CGRect) -> Bool {
        guard let own = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let mine = own.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }),
              (mine[kCGWindowOwnerPID as String] as? pid_t) == pid, (mine[kCGWindowIsOnscreen as String] as? Bool) == true,
              let bounds = (mine[kCGWindowBounds as String] as? [String: Any]).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
              bounds.contains(corridor),
              let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], windowID) as? [[String: Any]]
        else { return false }
        let curtains = RaisedCurtainRegistry.current()
        for info in above {
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            guard let rect = (info[kCGWindowBounds as String] as? [String: Any])
                .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }) else { return false }
            guard rect.intersects(corridor) else { continue }
            let id = (info[kCGWindowNumber as String] as? UInt32)
                ?? (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let owner = info[kCGWindowOwnerPID as String] as? pid_t
                ?? (info[kCGWindowOwnerPID as String] as? NSNumber).map { pid_t($0.int32Value) }
            if DarkenFacts.isExactRaisedCurtain(windowID: id, pid: owner, curtains: curtains) { continue }
            return false
        }
        return true
    }

    func hits(_ point: CGPoint, splitter: AXUIElement) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return false }
        var owner: pid_t = 0
        return AXUIElementGetPid(hit, &owner) == .success && owner == pid && CFEqual(hit, splitter)
    }

    /// Only kinds of input the drag never posts: a moved mouse, a key, a scroll, another button.
    func localInput(since: TimeInterval) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let kinds: [CGEventType] = [.mouseMoved, .keyDown, .flagsChanged, .scrollWheel, .rightMouseDown, .otherMouseDown]
        let idle = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        return now - idle > since
    }

    func pointer(at point: CGPoint) -> Bool {
        guard let location = CGEvent(source: nil)?.location else { return false }
        return abs(location.x - point.x) <= 1.5 && abs(location.y - point.y) <= 1.5
    }
}
