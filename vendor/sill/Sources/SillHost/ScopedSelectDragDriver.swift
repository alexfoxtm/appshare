import CoreGraphics
import Foundation
import StreamProtocol

@MainActor
protocol ScopedSelectDragEnvironment {
    var now: TimeInterval { get }
    func pause(for seconds: TimeInterval)
    func canStart() -> Bool
    func permits(point: CGPoint, anchor: Bool, until deadline: TimeInterval) -> Bool
    func localInput(since start: TimeInterval) -> Bool
    func pointer() -> CGPoint?
}

@MainActor
protocol ScopedSelectDragMouseSink {
    func warp(to point: CGPoint) -> Bool
    /// A successful down reserves its corresponding up before posting.
    func down(at point: CGPoint) -> Bool
    func drag(to point: CGPoint, from previous: CGPoint) -> Bool
    func up(at point: CGPoint)
}

/// One synchronous burst. The caller has already checked the exact recipient and control grant.
@MainActor
enum ScopedSelectDragDriver {
    static let maximumBurst: TimeInterval = 0.600
    static let stepInterval: TimeInterval = 0.008

    @discardableResult
    static func replay(_ payload: Data, grant: UUID, frame: CGRect, environment: ScopedSelectDragEnvironment,
                       mouse: ScopedSelectDragMouseSink) -> Bool {
        guard let stroke = ScopedSelectDrag.decode(payload), stroke.grant == grant.uuidString.lowercased(),
              frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite,
              frame.width > 0, frame.height > 0 else { return false }
        let points = stroke.points.map { point in
            CGPoint(x: (frame.minX + point.x * frame.width).rounded(.down),
                    y: (frame.minY + point.y * frame.height).rounded(.down))
        }

        let start = environment.now
        let deadline = start + maximumBurst
        guard environment.canStart(), let home = environment.pointer() else { return false }
        let anchor = points[0]
        let interval = min(stepInterval, max(0.006, Double(stroke.heldMs) / 1_000 / Double(points.count)))
        var lastPosted: CGPoint?
        var movedPointer = false

        func ready(at point: CGPoint) -> Bool {
            guard environment.now < deadline, let cursor = environment.pointer(),
                  abs(cursor.x - point.x) <= 0.5, abs(cursor.y - point.y) <= 0.5 else { return false }
            return !environment.localInput(since: start)
        }

        func permits(_ point: CGPoint, from previous: CGPoint, anchor: Bool = false) -> Bool {
            ready(at: previous) && point.x > frame.minX && point.x < frame.maxX
                && point.y > frame.minY && point.y < frame.maxY
                && environment.permits(point: point, anchor: anchor, until: deadline)
                && ready(at: previous)
        }

        func place(_ point: CGPoint, from previous: CGPoint) -> Bool {
            if point != previous {
                // A failed warp/readback still needs restoration if the pointer moved.
                movedPointer = true
                guard mouse.warp(to: point) else { return false }
            }
            return ready(at: point)
        }

        func waitForNextStep() {
            let remaining = deadline - environment.now
            if remaining > 0 { environment.pause(for: min(interval, remaining)) }
        }

        func postBurst() -> Bool {
            guard permits(anchor, from: home, anchor: true), place(anchor, from: home),
                  permits(anchor, from: anchor, anchor: true), mouse.down(at: anchor) else { return false }
            lastPosted = anchor
            for point in points.dropFirst() {
                waitForNextStep()
                guard let previous = lastPosted, permits(point, from: previous), place(point, from: previous),
                      mouse.drag(to: point, from: previous) else { return false }
                lastPosted = point
            }

            waitForNextStep()
            guard let last = lastPosted else { return false }
            return permits(last, from: last)
        }

        let completed = postBurst()
        if let lastPosted { mouse.up(at: lastPosted) }
        let restored = !movedPointer || mouse.warp(to: home)
        return completed && restored
    }

    /// AX path roles are ordered from the hit to the exact shared window.
    static func textAnchor(roles: [String]) -> Bool {
        guard let leaf = roles.first else { return false }
        let excluded: Set<String> = [
            "AXSecureTextField", "AXImage", "AXRow", "AXCell", "AXList", "AXListItem", "AXOutline",
            "AXToolbar", "AXTitleBar", "AXButton", "AXLink", "AXMenuItem", "AXMenu", "AXFile", "AXIcon", "AXLayoutItem",
        ]
        guard excluded.isDisjoint(with: roles) else { return false }
        return ["AXStaticText", "AXTextArea", "AXTextField"].contains(leaf)
            || roles.dropFirst().contains("AXWebArea")
    }
}

#if !SCOPED_SELECT_DRAG_FIXTURE
import AppKit
import ApplicationServices
import Carbon

/// Live reads and posts for one exact AX window. The coordinator supplies its current share/lock
/// check and the same cover probe used by scoped clicks, with the expected publication frame.
@MainActor
final class LiveScopedSelectDrag: ScopedSelectDragEnvironment, ScopedSelectDragMouseSink {
    private let window: AXUIElement
    private let app: AXUIElement
    private let pid: pid_t
    private let windowID: CGWindowID
    private let frame: CGRect
    private let launched: WindowOwnerLaunch
    private let allowsAction: () -> Bool
    private let pointUncovered: (CGPoint, CGWindowID, pid_t, CGRect) -> Bool
    private let source: CGEventSource?
    private let tap: CGEventTapLocation
    private let system = AXUIElementCreateSystemWide()

    private var release: CGEvent?
    private var leftDowns: UInt32 = 0
    private var leftDrags: UInt32 = 0
    private var postedDowns: UInt32 = 0
    private var postedDrags: UInt32 = 0

    init(window: AXUIElement, pid: pid_t, windowID: CGWindowID, frame: CGRect, launched: WindowOwnerLaunch,
         sessionTap: Bool, allowsAction: @escaping () -> Bool,
         pointUncovered: @escaping (CGPoint, CGWindowID, pid_t, CGRect) -> Bool) {
        self.window = window
        self.app = AXUIElementCreateApplication(pid)
        self.pid = pid
        self.windowID = windowID
        self.frame = frame
        self.launched = launched
        self.tap = sessionTap ? .cgSessionEventTap : .cghidEventTap
        self.source = CGEventSource(stateID: .hidSystemState)
        self.source?.localEventsSuppressionInterval = ScopedWheelScroll.warpSuppression
        self.allowsAction = allowsAction
        self.pointUncovered = pointUncovered
    }

    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func pause(for seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    func canStart() -> Bool {
        guard release == nil, source != nil, pid > 0, windowID > 0, canPost() else { return false }
        leftDowns = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
        leftDrags = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDragged)
        postedDowns = 0
        postedDrags = 0
        return !ScopedWheelHit.buttonsDown() && ScopedWheelHit.localIdle() >= ScopedWheelScroll.localIdleRequired
    }

    private func canPost() -> Bool {
        allowsAction() && AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled()
            && NSWorkspace.shared.frontmostApplication.map { $0.processIdentifier == pid && launched.matches($0) } == true
    }

    func permits(point: CGPoint, anchor: Bool, until deadline: TimeInterval) -> Bool {
        guard now < deadline, canPost(),
              ScopedPopupClick.strictlyInside(point, frame), ScopedWheelScroll.onDisplay(point, ScopedWheelHit.displayFrames())
        else { return false }

        let snapshot = ScopedWheelHit.snapshot(windowID: windowID, pid: pid)
        guard snapshot.liveFrame == frame, !ScopedWheelScroll.popupMenuOpen(snapshot.windows) else { return false }

        // Use the same focused-window proof as WindowSizer with the remaining burst budget.
        let access = ScopedAXAccess(deadline: deadline)
        guard let focused = access.element(app, kAXFocusedWindowAttribute), CFEqual(focused, window),
              let hit = ScopedWheelHit.withMessagingTimeout(Float(deadline - now), set: {
                  AXUIElementSetMessagingTimeout(system, $0)
              }, {
                  var hit: AXUIElement?
                  guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success
                  else { return nil as AXUIElement? }
                  return hit
              }),
              let path = access.path(from: hit, through: window, pid: pid), access.hasTime else { return false }
        if anchor {
            let roles = path.compactMap { access.roleNotes.role(of: $0) }
            guard roles.count == path.count, ScopedSelectDragDriver.textAnchor(roles: roles) else { return false }
        }
        return pointUncovered(point, windowID, pid, frame) && canPost()
    }

    func localInput(since start: TimeInterval) -> Bool {
        for type in ScopedWheelScroll.idleEventTypes {
            // A HID post can advance the clock for its own left-down and left-drag. Count
            // events of those types separately so an excess event interrupts the burst.
            if tap == .cghidEventTap && (type == .leftMouseDown || type == .leftMouseDragged) { continue }
            let age = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)
            if age >= 0, age.isFinite, now - age >= start { return true }
        }
        guard tap == .cghidEventTap else { return false }
        let downs = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDown)
        let drags = CGEventSource.counterForEventType(.hidSystemState, eventType: .leftMouseDragged)
        return downs &- leftDowns > postedDowns || drags &- leftDrags > postedDrags
    }

    func pointer() -> CGPoint? {
        guard let location = PointerWatch.pointerLocation() else { return nil }
        guard location.x.isFinite, location.y.isFinite else { return nil }
        return location
    }

    func warp(to point: CGPoint) -> Bool {
        ScopedWheelPoster.warp(to: point, source: source)
    }

    func down(at point: CGPoint) -> Bool {
        guard let down = event(.leftMouseDown, at: point), let up = event(.leftMouseUp, at: point),
              canPost(), !ScopedWheelHit.buttonsDown() else { return false }
        release = up
        post(down)
        postedDowns += 1
        return true
    }

    func drag(to point: CGPoint, from previous: CGPoint) -> Bool {
        guard release != nil, let drag = event(.leftMouseDragged, at: point), canPost() else { return false }
        drag.setIntegerValueField(.mouseEventDeltaX, value: Int64(point.x - previous.x))
        drag.setIntegerValueField(.mouseEventDeltaY, value: Int64(point.y - previous.y))
        post(drag)
        postedDrags += 1
        return true
    }

    func up(at point: CGPoint) {
        guard let release else { return }
        self.release = nil
        release.location = point
        post(release)
    }

    private func event(_ type: CGEventType, at point: CGPoint) -> CGEvent? {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: .left) else { return nil }
        event.flags = []
        event.setIntegerValueField(.mouseEventNumber, value: 0)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        return event
    }

    private func post(_ event: CGEvent) {
        event.timestamp = CGEventTimestamp(now * 1_000_000_000)
        event.post(tap: tap)
    }
}
#endif
