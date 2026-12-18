import CoreGraphics
import Foundation

/// Horizontal pixel wheel for one shared window. One lease keeps the anchor it was placed at.
/// Checked by Tests/checks/scoped-wheel-scroll.
enum ScopedWheelScroll {
    /// Only a successful post pushes this out. The restore timer services it.
    static let restoreQuiet: TimeInterval = 0.4
    static let anchorSlop: CGFloat = 0.5
    /// A warp is claimed only when the readback is this close to the checked anchor.
    static let claimSlop: CGFloat = 1
    /// A warp that was not claimed goes back home when the readback is this close to the anchor:
    /// the warp's own whole-point rounding (at most √2 pt) put the pointer there, not the user.
    static let strandSlop: CGFloat = 1.5
    static let inset: CGFloat = 4
    static let hitFresh: TimeInterval = 0.25
    static let localIdleRequired: TimeInterval = 1.5
    static let refusalInterval: TimeInterval = 2
    static let popupLayer: Int = 101
    /// Default warp suppression is 0.25 s and swallows the wheel posted straight after the warp.
    static let warpSuppression: Double = 0

    /// Cursor placement with the warp's 250 ms local-event suppression cleared: a warp otherwise
    /// drops the next HID click and turns a mouseMoved into a zero-delta no-op.
    @discardableResult
    static func warp(to point: CGPoint, source: CGEventSource?) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        source?.localEventsSuppressionInterval = warpSuppression
        let warped = CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
        source?.localEventsSuppressionInterval = warpSuppression
        return warped == .success
    }
    static let probeBudget: TimeInterval = 0.05
    static let clickSlack: TimeInterval = 0.005

    /// Trackpad gesture event raw values matching `NSEvent.EventType` (rotate, beginGesture,
    /// endGesture, gesture, magnify, swipe). `CGEventSource.secondsSinceLastEventType` reports them
    /// when passed as `CGEventType(rawValue:)`. No raw type from 32 up (smartMagnify and later): on
    /// macOS 27 the HID system answers those with the age of the newest HID input, including
    /// AppShare’s popup click posts. Scoped wheels post at the session tap.
    static let gestureEventTypes: [CGEventType] = [
        18, // rotate
        19, // beginGesture
        20, // endGesture
        29, // gesture
        30, // magnify
        31, // swipe
    ].compactMap(CGEventType.init(rawValue:))

    static let idleEventTypes: [CGEventType] = [
        .mouseMoved,
        .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        .scrollWheel,
        .keyDown, .keyUp, .flagsChanged,
    ] + gestureEventTypes

    static func isMouse(_ type: CGEventType) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return true
        default:
            return false
        }
    }

    /// One phase-less horizontal wheel. Axis 1 (vertical) stays 0. Positive axis 2 moves content right.
    struct PostedWheel: Equatable {
        var wheel1: Int32
        var wheel2: Int32
        var scrollPhase: Int64
        var momentumPhase: Int64
        var continuous: Int64
        var flagsRaw: UInt64

        static func horizontal(_ pixels: Int32) -> PostedWheel {
            PostedWheel(wheel1: 0, wheel2: pixels, scrollPhase: 0, momentumPhase: 0, continuous: 1, flagsRaw: 0)
        }
    }

    struct ListedWindow: Equatable {
        var id: UInt32
        var layer: Int
        var alpha: Double
        var bounds: CGRect
        var onScreen: Bool
        var owner: String?
        var pid: Int32?
        init(id: UInt32, layer: Int, alpha: Double, bounds: CGRect, onScreen: Bool, owner: String? = nil, pid: Int32? = nil) {
            self.id = id
            self.layer = layer
            self.alpha = alpha
            self.bounds = bounds
            self.onScreen = onScreen
            self.owner = owner
            self.pid = pid
        }
    }

    struct Snapshot: Equatable {
        var windows: [ListedWindow]
        /// The shared window's live bounds, when that window is on screen in `windows`.
        var liveFrame: CGRect?
    }

    enum Hit: Equatable {
        case web
        case native
        case indeterminate
    }

    struct Lease: Equatable {
        var home: CGPoint
        var parked: CGPoint
        var anchor: CGPoint
        var hitVerifiedAt: TimeInterval
        var restoreAt: TimeInterval
    }

    enum State: Equatable {
        case idle
        case leased(Lease)
    }

    static func wheelWanted(dx: Double, dy: Double, search: ScopedWheelSearch.Result = .absent, native: Bool = false) -> Bool {
        guard !native, search == .absent, dx.isFinite, dy.isFinite, abs(dx) > abs(dy) else { return false }
        return true
    }

    static func searchSkip(dx: Double, dy: Double, search: ScopedWheelSearch.Result, native: Bool) -> String? {
        guard !native, search != .absent, search != .present, dx.isFinite, dy.isFinite, abs(dx) > abs(dy) else { return nil }
        return "search"
    }

    static func isForeignPointer(_ type: CGEventType) -> Bool {
        type == .scrollWheel || isMouse(type)
    }

    /// A popup click dated inside its window counts only while the cursor is still on that click.
    static func mouseAge(age: (CGEventType) -> TimeInterval, now: TimeInterval, cursor: CGPoint?) -> TimeInterval {
        mouseAge(age: age, clock: { now }, cursor: cursor)
    }

    static func mouseAge(age: (CGEventType) -> TimeInterval, clock: () -> TimeInterval, cursor: CGPoint?) -> TimeInterval {
        var mouse = TimeInterval.infinity
        for type in idleEventTypes where isMouse(type) {
            let eventAge = age(type)
            guard eventAge.isFinite, eventAge >= 0 else { continue }
            mouse = min(mouse, eventAge)
        }
        return AppShareOwnHID.adjust(mouseAge: mouse, now: clock(), cursor: cursor)
    }

    static func localIdle(age: (CGEventType) -> TimeInterval, now: TimeInterval = 0, cursor: CGPoint? = nil) -> TimeInterval {
        localIdle(age: age, clock: { now }, cursor: cursor)
    }

    static func localIdle(age: (CGEventType) -> TimeInterval, clock: () -> TimeInterval, cursor: CGPoint? = nil) -> TimeInterval {
        var other = TimeInterval.infinity
        for type in idleEventTypes where !isMouse(type) {
            let eventAge = age(type)
            guard eventAge.isFinite, eventAge >= 0 else { continue }
            other = min(other, eventAge)
        }
        let mouse = mouseAge(age: age, clock: clock, cursor: cursor)
        return min(mouse, other)
    }

    static func deadlineDue(restoreAt: TimeInterval, now: TimeInterval) -> Bool {
        !restoreAt.isFinite || (now.isFinite && now >= restoreAt)
    }

    static func inside(_ point: CGPoint, _ rect: CGRect, margin: CGFloat) -> Bool {
        guard margin >= 0, rect.width > margin * 2, rect.height > margin * 2,
              point.x.isFinite, point.y.isFinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return false }
        return point.x >= rect.minX + margin && point.x <= rect.maxX - margin
            && point.y >= rect.minY + margin && point.y <= rect.maxY - margin
    }

    static func onDisplay(_ point: CGPoint, _ displays: [CGRect]) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        return displays.contains { $0.contains(point) }
    }

    static func near(_ a: CGPoint, _ b: CGPoint, slop: CGFloat) -> Bool {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return dx * dx + dy * dy <= slop * slop
    }

    static func claims(_ parked: CGPoint, anchor: CGPoint, live: CGRect) -> Bool {
        near(parked, anchor, slop: claimSlop) && inside(parked, live, margin: 0)
    }

    /// `CGWarpMouseCursorPosition` lands on whole points: on macOS 27 with 2x displays a target 0.80,
    /// 0.80 past a whole point reads back 1.13 pt away, past the 1 pt claim. A packet's anchor is a
    /// fraction of the frame, so it is floored before the gate, and the warp then lands on the very
    /// point the gate checked, the claim tests and the wheel is posted at.
    static func wholePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x.rounded(.down), y: point.y.rounded(.down))
    }

    static func isPopupMenu(_ window: ListedWindow) -> Bool {
        window.onScreen && window.layer == popupLayer
    }

    static func popupMenuOpen(_ windows: [ListedWindow]) -> Bool {
        windows.contains(where: isPopupMenu)
    }

    static func isDockBackground(_ window: ListedWindow, displays: [CGRect]) -> Bool {
        guard window.layer == 20, window.owner == "Dock" else { return false }
        return displays.contains { matchesDisplay(window.bounds, $0) }
    }

    static func matchesDisplay(_ bounds: CGRect, _ display: CGRect) -> Bool {
        guard bounds.width > 0, bounds.height > 0, display.width > 0, display.height > 0,
              bounds.width.isFinite, bounds.height.isFinite,
              display.width.isFinite, display.height.isFinite else { return false }
        return abs(bounds.minX - display.minX) <= 1 && abs(bounds.minY - display.minY) <= 1
            && abs(bounds.maxX - display.maxX) <= 1 && abs(bounds.maxY - display.maxY) <= 1
    }

    static func covers(anchor: CGPoint, windows: [ListedWindow], sharedID: UInt32, displays: [CGRect] = [],
                       curtains: [DarkenFacts.RaisedCurtain] = []) -> Bool {
        guard anchor.x.isFinite, anchor.y.isFinite else { return true }
        for window in windows {
            if window.id == sharedID { return false }
            guard window.onScreen, window.alpha > 0, window.bounds.contains(anchor) else { continue }
            if isDockBackground(window, displays: displays) { continue }
            if DarkenFacts.isExactRaisedCurtain(windowID: window.id, pid: window.pid, curtains: curtains) { continue }
            return true
        }
        return false
    }

    static func percentile95(_ samples: [Double]) -> Double? {
        let finite = samples.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return nil }
        if finite.count == 1 { return finite[0] }
        let rank = 0.95 * Double(finite.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = min(lower + 1, finite.count - 1)
        let fraction = rank - Double(lower)
        return finite[lower] * (1 - fraction) + finite[upper] * fraction
    }

    static func leaseEndedLine(why: String, samples: [Double]) -> String {
        let p95 = percentile95(samples) ?? 0
        return String(format: "scoped scroll: wheel lease ended (%@), gate p95 %.2f ms over %d packets",
                      why, p95, samples.count)
    }

    static let leaseStartedLine = "scoped scroll: wheel horizontal at the pointer (web content, no AX scroll bar)"

    static func refusalLine(_ reason: String) -> String {
        "scoped scroll: wheel refused (\(reason))"
    }

    static func skipLine(_ reason: String) -> String {
        "scoped scroll: wheel skipped (\(reason))"
    }

    /// A packet the gate passed that still posted nothing: `pointer`, `warp`, `claim` or `post`.
    static func failureLine(_ reason: String) -> String {
        "scoped scroll: wheel failed (\(reason))"
    }

    enum Arm: Equatable {
        case none
        /// `restoreAt` is already due. The caller restores in this turn and does not schedule.
        case due
        case sleep(TimeInterval)
    }
}

/// Whether the horizontal Accessibility search may wheel. Only `.absent` may: every horizontal
/// read finished and found nothing. A failed read is `.indeterminate`. A budget timeout is
/// `.unresolved` and may be retried once, on a horizontal-dominant packet.
struct ScopedWheelSearch: Equatable {
    enum Result: Equatable {
        case unresolved, absent, present, indeterminate
    }

    enum Read: Equatable {
        case found, missing, failed
    }

    private(set) var result: Result = .unresolved
    private var retry = false
    private var retries = 0
    var shouldRetry: Bool { retry && result == .unresolved && retries == 0 }

    mutating func begin() {
        result = .unresolved
        retry = false
        retries = 0
    }

    mutating func timedOut() {
        result = .unresolved
        retry = true
    }

    mutating func found() {
        result = .present
        retry = false
    }

    /// A failed read is indeterminate even when the budget also ran out. Only a finished
    /// search of successful reads can be absent. A spent budget with no failure stays unresolved.
    static func horizontalSearch(bar: Read, actions: Read, budgetLeft: Bool) -> Result {
        if bar == .failed || actions == .failed { return .indeterminate }
        if !budgetLeft { return .unresolved }
        if bar == .found || actions == .found { return .present }
        return .absent
    }

    mutating func noteHorizontal(bar: Read, actions: Read, budgetLeft: Bool) {
        result = Self.horizontalSearch(bar: bar, actions: actions, budgetLeft: budgetLeft)
        retry = result == .unresolved
    }

    /// One horizontal-only retry for this stroke. A vertical-dominant packet does not take it.
    mutating func takeRetry(dx: Double, dy: Double) -> Bool {
        guard shouldRetry, dx.isFinite, dy.isFinite, abs(dx) > abs(dy) else { return false }
        retries += 1
        return true
    }

    struct HorizontalHit<Target> {
        var target: Target?
        var bar: Read
        var actions: Read
    }

    struct WalkOutcome<Target> {
        var vertical: Target?
        var horizontal: Target?
        var failedBar = false
        var failedActions = false
    }

    /// Walks `path.dropLast()` for vertical (when `vertical` is true) and horizontal targets. Each
    /// axis stops on its first target and the other keeps walking. A failed horizontal read is
    /// remembered and the walk goes on outward, as before the wheel, so an outer bar still scrolls;
    /// with no target the failure leaves the search indeterminate. A read that fails once the budget
    /// has run out is the timeout, not a failed read: the walk ends unresolved and may be retried.
    /// A retry (`vertical == false`) reads horizontal only.
    static func walkTargets<Node, Target>(
        _ path: [Node],
        vertical: Bool,
        hasTime: () -> Bool,
        readVertical: (Node) -> Target?,
        readHorizontal: (Node) -> HorizontalHit<Target>
    ) -> WalkOutcome<Target> {
        var outcome = WalkOutcome<Target>()
        for candidate in path.dropLast() {
            let needVertical = vertical && outcome.vertical == nil
            let needHorizontal = outcome.horizontal == nil
            guard hasTime(), needVertical || needHorizontal else { break }
            if needVertical { outcome.vertical = readVertical(candidate) }
            if hasTime(), needHorizontal {
                let hit = readHorizontal(candidate)
                let inTime = hasTime()
                if hit.bar == .failed, inTime { outcome.failedBar = true }
                if hit.actions == .failed, inTime { outcome.failedActions = true }
                if let found = hit.target { outcome.horizontal = found }
            }
        }
        return outcome
    }

    mutating func finishWalk<Target>(_ walk: WalkOutcome<Target>, hasTime: Bool) {
        if walk.horizontal != nil {
            found()
        } else if walk.failedBar || walk.failedActions {
            noteHorizontal(bar: walk.failedBar ? .failed : .missing,
                           actions: walk.failedActions ? .failed : .missing,
                           budgetLeft: hasTime)
        } else if !hasTime {
            timedOut()
        } else {
            noteHorizontal(bar: .missing, actions: .missing, budgetLeft: true)
        }
    }
}

/// What the lease reads and posts. The check supplies fakes. The host supplies the window server.
final class ScopedWheelIO {
    var now: () -> TimeInterval = { 0 }
    var pointer: () -> CGPoint? = { nil }
    var buttonsDown: () -> Bool = { false }
    var snapshot: () -> ScopedWheelScroll.Snapshot = { .init(windows: [], liveFrame: nil) }
    var displays: () -> [CGRect] = { [] }
    var grantedFrame: () -> CGRect = { .null }
    var grant: () -> Bool = { false }
    /// The argument stands for the cursor in the popup click mask: the lease's home while the lease
    /// holds the pointer parked, nil to read the live cursor.
    var localIdle: (CGPoint?) -> TimeInterval = { _ in 0 }
    var secureInput: () -> Bool = { true }
    var postAccess: () -> Bool = { false }
    var probeHit: (CGPoint) -> ScopedWheelScroll.Hit = { _ in .indeterminate }
    var warp: (CGPoint) -> Bool = { _ in false }
    var post: (ScopedWheelScroll.PostedWheel, CGPoint) -> Bool = { _, _ in false }
    var log: (String) -> Void = { _ in }
    /// Runs the gate once and returns its duration in milliseconds.
    var measure: (() -> Void) -> Double = { body in body(); return 0 }
}

/// One lease and its restore deadline. Packets call `horizontal`. The host calls `service` when
/// the deadline is due, and `release` for Stop, refit, disconnect, replacement and `began`.
struct ScopedWheelSession {
    private(set) var state: ScopedWheelScroll.State = .idle
    /// A completed read of this stroke found native content. Cleared by `endGesture` (`endStroke`).
    private(set) var blocksWheel = false
    private var remainder: Double = 0
    private var samples: [Double] = []
    private var loggedAt: [String: TimeInterval] = [:]
    /// Do not probe again until this time after an indeterminate hit.
    private var probeAgainAt: TimeInterval?
    /// Hit time to store when a probe ran and passed. Nil when the cached hit was still fresh.
    private var verifiedHitAt: TimeInterval?

    var hasLease: Bool {
        if case .leased = state { return true }
        return false
    }

    mutating func rememberNative() { blocksWheel = true }

    /// The Accessibility stroke ended. The next stroke may be web again. Does not move the pointer.
    mutating func endGesture() {
        blocksWheel = false
        remainder = 0
    }

    func arm(now: TimeInterval) -> ScopedWheelScroll.Arm {
        guard case .leased(let lease) = state else { return .none }
        let delay = lease.restoreAt - now
        if ScopedWheelScroll.deadlineDue(restoreAt: lease.restoreAt, now: now) || !delay.isFinite { return .due }
        return .sleep(delay)
    }

    @discardableResult
    mutating func horizontal(points: Double, anchor: CGPoint, windowID: UInt32, io: ScopedWheelIO) -> Bool {
        if case .leased(let lease) = state, ScopedWheelScroll.deadlineDue(restoreAt: lease.restoreAt, now: io.now()) {
            restore(why: "quiet", io: io)
        }
        if blocksWheel { return false }
        let saved = remainder
        guard let pixels = wholePixels(points) else { return false }
        if current != nil, !stillParked(io) {
            remainder = saved
            drop(why: "moved", io: io)
            return false
        }
        let target = current?.anchor ?? ScopedWheelScroll.wholePoint(anchor)
        var decision: Decision = .skip
        let elapsed = io.measure {
            decision = self.gate(anchor: target, windowID: windowID, io: io)
        }
        switch decision {
        case .skip:
            remainder = saved
            if case .leased = state { samples.append(elapsed) }
        case .refuse(let reason):
            refuse(reason, saved: saved, elapsed: elapsed, io: io)
        case .post:
            let opening = current == nil
            if !opening, !stillParked(io) {
                remainder = saved
                drop(why: "moved", io: io)
                return false
            }
            switch placeAndPost(pixels: pixels, anchor: target, opening: opening, windowID: windowID, io: io) {
            case .failed(let reason):
                remainder = saved
                verifiedHitAt = nil
                noteFailure(reason, io: io)
            case .refused(let reason):
                refuse(reason, saved: saved, elapsed: elapsed, io: io)
            case .opened(let home, let parked):
                // A non-finite clock makes `restoreAt` non-finite, which is already due: the host's
                // `arm` services it at once, through the parked and button test of `restore`.
                let now = io.now()
                samples.append(elapsed)
                state = .leased(.init(home: home, parked: parked, anchor: target,
                                       hitVerifiedAt: verifiedHitAt ?? now,
                                       restoreAt: now + ScopedWheelScroll.restoreQuiet))
                verifiedHitAt = nil
                io.log(ScopedWheelScroll.leaseStartedLine)
                return true
            case .continued:
                samples.append(elapsed)
                let now = io.now()
                if var lease = current, now.isFinite {
                    lease.restoreAt = now + ScopedWheelScroll.restoreQuiet
                    lease.hitVerifiedAt = verifiedHitAt ?? lease.hitVerifiedAt
                    state = .leased(lease)
                }
                verifiedHitAt = nil
                return true
            }
        }
        return false
    }

    mutating func release(why: String, io: ScopedWheelIO) {
        guard current != nil else { return }
        restore(why: why, io: io)
    }

    /// The pointer is about to be moved by someone else. End the lease and leave it where it is.
    mutating func drop(why: String, io: ScopedWheelIO) {
        guard current != nil else { return }
        finish(why: why, warpHome: false, io: io)
    }

    /// Restores when the deadline is due. A timer that woke early does not steal the lease.
    mutating func service(io: ScopedWheelIO) {
        guard case .leased(let lease) = state else { return }
        if ScopedWheelScroll.deadlineDue(restoreAt: lease.restoreAt, now: io.now()) { restore(why: "quiet", io: io) }
    }

    mutating func noteSkip(_ reason: String, now: TimeInterval, log: (String) -> Void) {
        noteLine(ScopedWheelScroll.skipLine(reason), key: "skip:\(reason)", now: now, log: log)
    }

    private var current: ScopedWheelScroll.Lease? {
        if case .leased(let lease) = state { return lease }
        return nil
    }

    private enum Decision {
        case skip
        case refuse(String)
        case post
    }

    private enum Placement {
        case failed(String)
        case refused(String)
        case opened(home: CGPoint, parked: CGPoint)
        case continued
    }

    private mutating func refuse(_ reason: String, saved: Double, elapsed: Double, io: ScopedWheelIO) {
        remainder = saved
        verifiedHitAt = nil
        noteRefusal(reason, now: io.now(), io: io)
        if case .leased = state {
            samples.append(elapsed)
            restore(why: "refusal", io: io)
        }
    }

    private mutating func wholePixels(_ points: Double) -> Int32? {
        guard points.isFinite else { return nil }
        let exact = points + remainder
        guard exact.isFinite else { remainder = 0; return nil }
        let limit = Double(Int32.max)
        let whole = min(max(exact.rounded(), -limit), limit)
        let next = exact - whole
        remainder = abs(next) >= 1 ? 0 : next
        let pixels = Int32(whole)
        return pixels == 0 ? nil : pixels
    }

    private mutating func gate(anchor: CGPoint, windowID: UInt32, io: ScopedWheelIO) -> Decision {
        if !io.grant() { return .refuse("noGrant") }
        let granted = io.grantedFrame()
        let shot = io.snapshot()
        guard let live = shot.liveFrame, live == granted else { return .refuse("frame") }
        if !ScopedWheelScroll.inside(anchor, granted, margin: ScopedWheelScroll.inset) { return .refuse("outside") }
        if !ScopedWheelScroll.onDisplay(anchor, io.displays()) { return .refuse("offDisplay") }
        if covered(anchor, windowID: windowID, windows: shot.windows, io: io) { return .refuse("covered") }
        if ScopedWheelScroll.popupMenuOpen(shot.windows) { return .refuse("menu") }
        if io.buttonsDown() { return .refuse("button") }
        if io.localIdle(maskCursor(io)) < ScopedWheelScroll.localIdleRequired { return .refuse("localInput") }
        if io.secureInput() { return .refuse("secureInput") }
        if !io.postAccess() { return .refuse("noPostAccess") }
        let now = io.now()
        if let lease = current, now >= lease.hitVerifiedAt, now - lease.hitVerifiedAt < ScopedWheelScroll.hitFresh {
            return .post
        }
        if let again = probeAgainAt, now.isFinite, now < again {
            noteSkip("probe", now: now) { io.log($0) }
            return .skip
        }
        switch io.probeHit(anchor) {
        case .indeterminate:
            if now.isFinite { probeAgainAt = now + ScopedWheelScroll.hitFresh }
            noteSkip("probe", now: now) { io.log($0) }
            return .skip
        case .native:
            probeAgainAt = nil
            blocksWheel = true
            return .refuse("notWeb")
        case .web:
            probeAgainAt = nil
            verifiedHitAt = now
            return .post
        }
    }

    /// The full volatile gate, read again after a probe and immediately before the warp or the post.
    private func recheck(anchor: CGPoint, windowID: UInt32, io: ScopedWheelIO) -> (reason: String?, live: CGRect) {
        if io.buttonsDown() { return ("button", .null) }
        if io.localIdle(maskCursor(io)) < ScopedWheelScroll.localIdleRequired { return ("localInput", .null) }
        if io.secureInput() { return ("secureInput", .null) }
        let shot = io.snapshot()
        guard let live = shot.liveFrame, live == io.grantedFrame() else { return ("frame", .null) }
        if covered(anchor, windowID: windowID, windows: shot.windows, io: io) { return ("covered", live) }
        if ScopedWheelScroll.popupMenuOpen(shot.windows) { return ("menu", live) }
        if !io.grant() { return ("noGrant", live) }
        if !io.postAccess() { return ("noPostAccess", live) }
        return (nil, live)
    }

    private func covered(_ anchor: CGPoint, windowID: UInt32, windows: [ScopedWheelScroll.ListedWindow], io: ScopedWheelIO) -> Bool {
        ScopedWheelScroll.covers(anchor: anchor, windows: windows, sharedID: windowID, displays: io.displays(),
                                 curtains: RaisedCurtainRegistry.current())
    }

    private func stillParked(_ io: ScopedWheelIO) -> Bool {
        guard let lease = current, let pointer = io.pointer() else { return false }
        return ScopedWheelScroll.near(pointer, lease.parked, slop: ScopedWheelScroll.anchorSlop)
    }

    /// The cursor the popup click mask tests. While the lease holds the pointer at its parked point
    /// that is the lease's home: the warp, not the user, moved the pointer off a click it was on.
    /// Otherwise nil, and the live cursor is read.
    private func maskCursor(_ io: ScopedWheelIO) -> CGPoint? {
        guard let lease = current, stillParked(io) else { return nil }
        return lease.home
    }

    /// Opening warps once. A continuation posts at the lease's anchor and does not warp. An opening
    /// whose warp moved the pointer and then cannot claim it or post puts it back home.
    private mutating func placeAndPost(pixels: Int32, anchor: CGPoint, opening: Bool, windowID: UInt32,
                                       io: ScopedWheelIO) -> Placement {
        let probed = verifiedHitAt != nil
        if !opening {
            if probed {
                let checked = recheck(anchor: anchor, windowID: windowID, io: io)
                if let reason = checked.reason { return .refused(reason) }
            }
            guard io.post(.horizontal(pixels), anchor) else {
                restore(why: "post", io: io)
                return .failed("post")
            }
            return .continued
        }
        guard let home = io.pointer() else { return .failed("pointer") }
        let checked = recheck(anchor: anchor, windowID: windowID, io: io)
        if let reason = checked.reason { return .refused(reason) }
        guard io.warp(anchor) else { return .failed("warp") }
        let readback = io.pointer()
        guard let parked = readback, ScopedWheelScroll.claims(parked, anchor: anchor, live: checked.live) else {
            unstrand(home: home, pointer: readback, warpedTo: anchor, slop: ScopedWheelScroll.strandSlop, io: io)
            return .failed("claim")
        }
        guard io.post(.horizontal(pixels), anchor) else {
            unstrand(home: home, pointer: io.pointer(), warpedTo: parked, slop: ScopedWheelScroll.anchorSlop, io: io)
            return .failed("post")
        }
        return .opened(home: home, parked: parked)
    }

    /// The opening warp moved the pointer and nothing was leased. Warp it home while it is still
    /// within `slop` of where that warp left it and no button is down. A pointer read anywhere else
    /// was moved by someone else and stays; an unreadable one stays, as on restore.
    private func unstrand(home: CGPoint, pointer: CGPoint?, warpedTo point: CGPoint, slop: CGFloat, io: ScopedWheelIO) {
        guard let pointer, ScopedWheelScroll.near(pointer, point, slop: slop), !io.buttonsDown() else { return }
        _ = io.warp(home)
    }

    /// Warps home only when the cursor is still at the claimed parked point and no button is down.
    private mutating func restore(why: String, io: ScopedWheelIO) {
        guard let lease = current else { return }
        let pointer = io.pointer()
        let parked = pointer.map { ScopedWheelScroll.near($0, lease.parked, slop: ScopedWheelScroll.anchorSlop) } == true
        let warpHome = parked && !io.buttonsDown()
        finish(why: why, warpHome: warpHome, home: lease.home, io: io)
    }

    private mutating func finish(why: String, warpHome: Bool, home: CGPoint? = nil, io: ScopedWheelIO) {
        let line = ScopedWheelScroll.leaseEndedLine(why: why, samples: samples)
        state = .idle
        remainder = 0
        samples = []
        verifiedHitAt = nil
        if warpHome, let home { _ = io.warp(home) }
        io.log(line)
    }

    private mutating func noteRefusal(_ reason: String, now: TimeInterval, io: ScopedWheelIO) {
        noteLine(ScopedWheelScroll.refusalLine(reason), key: reason, now: now) { io.log($0) }
    }

    private mutating func noteFailure(_ reason: String, io: ScopedWheelIO) {
        noteLine(ScopedWheelScroll.failureLine(reason), key: "fail:\(reason)", now: io.now()) { io.log($0) }
    }

    private mutating func noteLine(_ line: String, key: String, now: TimeInterval, log: (String) -> Void) {
        if let last = loggedAt[key], now >= last, now - last < ScopedWheelScroll.refusalInterval { return }
        loggedAt[key] = now
        log(line)
    }
}
