import Foundation
import AppKit
import QuartzCore
import CoreGraphics
import ApplicationServices
import Darwin
import StreamProtocol

/// Turns client input into CGEvents aimed at the streamed source.
///
/// The client sends positions as fractions of the video frame (0…1); everything here maps them
/// onto `rect`, the source's current screen rectangle in CG global coordinates (points, top-left
/// origin — the same space CGEvent uses), so the phone never learns anything about Mac geometry
/// and a window that moves or resizes just changes `rect`.
///
/// Threading: main actor. Input arrives on the network queue and hops here through the
/// coordinator, and posting CGEvents from the main thread is fine.
///
/// Every post of a pointer or scroll event is noted in the PointerWatch just before it happens
/// (`watch`), so the pointer moving under it reads as Sill's own motion, not the Mac's. A synthetic
/// host posts nothing (`dryRun`). A device's key held down repeats here, as the Mac's own keyboard
/// repeats a key (KeyRepeat: posted events never repeat by themselves).
@MainActor
final class InputInjector {
    /// Two downs of the same button within this time and distance are a double (then triple) click.
    private static let multiClickInterval: CFTimeInterval = 0.35
    private static let multiClickSlop: CGFloat = 12

    private struct ButtonState {
        var isDown = false
        /// The device whose down of it went last, while it is down: once the Mac no longer serves that
        /// device, its up of this button is the only input of it that still goes (RevokedInput).
        var owner: KeyStrokes.Device?
        var stageEpoch: UUID?
        var ordinaryAdmission: StageActionFence?
        var ownerOnly = false
        var rejectedDowns = RejectedStageButtonDowns()
        var clicks: Int64 = 1
        var lastDownAt: CFAbsoluteTime = -1_000
        var lastDownPoint: CGPoint = .zero
        var releaseTarget: NSRunningApplication?

        mutating func endClick() {
            isDown = false
            owner = nil
            stageEpoch = nil
            ordinaryAdmission = nil
            ownerOnly = false
            releaseTarget = nil
        }
    }

    /// A private source isolates synthetic events from flags and button state left in the HID table
    /// by other input tools. Pointer and scroll events restore the standard Mac modifiers explicitly.
    /// Every event this posts carries DarkenPolicy.eventTag, so a key AppShare injected is not a person at the Mac.
    private let source: CGEventSource? = {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        source.userData = DarkenPolicy.eventTag
        return source
    }()
    private var lastMoveArrival: CFTimeInterval = 0   // jitter probe, see apply()
    private var left = ButtonState()
    private var right = ButtonState()
    /// An Apple Pencil's left button, apart from kind 8's: as with Sidecar's Pencil, its down goes
    /// whoever else holds the button, and its stroke drags until its own up (PenTablet).
    private var penButton = ButtonState()

    /// The Mac's pointer (docs/pointer-visibility-plan.md §4.5): told just before each post of a
    /// pointer or scroll event, never after. The network queue reads the pointer while this posts,
    /// so a read could fall between the post taking effect and a note made after it, and take
    /// Sill's own move for the Mac's; that matters most for a held click, posted a second or more
    /// after it was read, when the arrival's settle is long over. Keys and text note nothing: they
    /// do not move the pointer.
    var watch: PointerWatch?
    /// A full-desktop pointer, scroll, or scroll gesture is about to post. A one-window wheel that
    /// still has the cursor parked lets go without warping it home.
    var onForeignPointer: () -> Void = {}
    /// A synthetic host (the plan's Q10): every event that would be posted is counted (`in.dry`,
    /// one per post: a pointer or scroll event one, a typed character or a Return two) and none
    /// reaches the Mac, since the test pattern is not the screen; the per-type counters stay at
    /// zero and no Accessibility reminder prints. With the TEST ONLY scripted pointer a pointer
    /// event moves that pointer to its position instead (PointerWatch.sillMoved(to:)).
    var dryRun = false
    /// TEST ONLY (SILL_TEST_INPUT_LOG=1, a synthetic host, which posts nothing: `testInputLog`): each
    /// event a dry run would post is printed with its flags ("Test input: key 49 up (none)"), plus
    /// the location of a button or scroll event ("Test input: left mouse down (none) at 756,474")
    /// and the check a key's up arms (`KeyUpCheck`). A scroll event
    /// says its point deltas, phase and place ("Test input: scroll dy 12 dx 0, gesture changed (none)
    /// at 756,474"), so a test reads which way a device's scroll went (positive dy moves the content
    /// down) and where it lands. A held key's repeat says so ("Test input: key 123 repeat (option)"),
    /// and its start says when the repeats come ("Test input: key 123 repeats after 0.50 s, every 0.033 s").
    var testLog = false
    /// The flags of the last keyboard event posted (a dry run's: that would have been), which the HID
    /// state table holds by KeyStrokes' inference: the check after a key's up reads the table against it.
    private var lastKeyFlags: UInt64 = 0
    /// Where the last pointer event went: a synthetic host's pointer, which it never reads.
    private var lastPointerLocation: CGPoint = .zero
    /// The streamed source's display's own pixel scale (StreamCoordinator sets it as each pipeline
    /// starts; nil for the test pattern): a position lands at most on that display's last pixel row
    /// and column (InputLanding).
    var displayScale: CGFloat?

    // MARK: Entry point

    /// One device's input. `device` is its connection, whose keys KeyStrokes keeps down until they
    /// come up or it leaves (`releaseKeys`). `rect` is the streamed source's rectangle, or `.null` for
    /// input with nowhere to land that still goes (`isUpOfSomethingDown`: StreamCoordinator), a
    /// button's up then going where the pointer is.
    func apply(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device,
               stageEpoch: UUID? = nil,
               stageReleaseOnly: Bool = false,
               ordinaryAdmission: StageActionFence? = nil,
               stageSuccessorOf: ((KeyStrokes.Device) -> Bool)? = nil,
               repeatAuthorization: (() -> Bool)? = nil,
               textAuthorization: (() -> Bool)? = nil,
               scrollAuthorization: ((CGPoint) -> Bool)? = nil) {
        defer { noteInputForSilence(from: device) }
        // A Mac off console takes nothing from a device but the up of what it holds down (LockPolicy,
        // docs/locked-mac-plan.md): the coordinator decides first; this is the last word before a post.
        if lockReading?() == .offConsole, !releasesWhatItHolds(event, from: device) {
            Stats.shared.bump("in.locked")
            return
        }
        if !dryRun { remindAboutAccessibilityIfNeeded() }
        switch event {
        case .pointer(let action, let x, let y, let pen):
            var landing = rect
            switch action {
            case .leftUp, .rightUp:
                let button = action == .leftUp ? \InputInjector.left : \InputInjector.right
                let held = self[keyPath: button]
                guard self[keyPath: button].rejectedDowns.allowsUp(
                    from: device, owner: held.owner, ownerOnly: held.ownerOnly || stageReleaseOnly || stageEpoch != nil,
                    stageSuccessorOf: stageSuccessorOf
                ) else { return }
                if held.stageEpoch != stageEpoch { landing = .null }
            case .leftDown, .rightDown:
                let held = action == .leftDown ? left : right
                if held.rejectedDowns.awaitsRetiredUp(from: device, successorOf: stageSuccessorOf) { return }
                if held.isDown && (held.ownerOnly || stageEpoch != nil) {
                    rejectPointerDown(event, from: device)
                    return
                }
            case .move:
                let held = left.isDown ? left : right
                // Moves have no button in the wire event. A refused press on either button
                // must not become a drag of a button held by a different device.
                if held.isDown, held.ownerOnly || stageEpoch != nil
                    || left.rejectedDowns.awaitsUp(from: device, successorOf: stageSuccessorOf)
                    || right.rejectedDowns.awaitsUp(from: device, successorOf: stageSuccessorOf) {
                    guard held.stageEpoch == stageEpoch, held.owner == device else { return }
                }
            }
            // Jitter probe: how evenly do pointer moves arrive? A Pencil or trackpad drag should
            // land every 8–16 ms; buckets above that are the stutter the device user feels.
            if action == .move {
                let now = CACurrentMediaTime()
                let gap = now - lastMoveArrival
                lastMoveArrival = now
                if gap < 1.0 {
                    if gap > 0.100 { Stats.shared.bump("in.gap>100ms") }
                    else if gap > 0.050 { Stats.shared.bump("in.gap>50ms") }
                    else if gap > 0.025 { Stats.shared.bump("in.gap>25ms") }
                }
            }
            pointer(action, at: point(x, y, in: landing), from: device, stageEpoch: stageEpoch,
                    ordinaryAdmission: ordinaryAdmission,
                    tablet: pen.flatMap {
                        PenTablet.point($0, x: x, y: y,
                                        tipDown: action == .leftDown || (action == .move && left.isDown))
                    })
        case .scroll(let x, let y, let dx, let dy):
            bindScroll(to: stageEpoch, authorization: scrollAuthorization, owner: device)
            scroll(at: point(x, y, in: rect), dx: dx * rect.width, dy: dy * rect.height)
        case .text(let string):
            type(string, from: device, authorization: textAuthorization)
        case .scrollGesture(let phase, let x, let y):
            bindScroll(to: stageEpoch, authorization: scrollAuthorization, owner: device,
                       starting: phase == .began || phase == .momentumBegan)
            scrollGesture(phase, at: point(x, y, in: rect))
        case .key(let hidUsage, let down, let modifiers):
            key(hidUsage: hidUsage, down: down, modifiers: modifiers, from: device,
                repeatAuthorization: repeatAuthorization)
        case .terminalShortcut:
            break
        case .magnify(let phase, let x, let y, let amount):
            pinch(.magnify, phase, at: point(x, y, in: rect), value: amount)
        case .rotate(let phase, let x, let y, let degrees):
            pinch(.rotate, phase, at: point(x, y, in: rect), value: degrees)
        }
    }

    /// Where a device's position lands on the Mac: its fraction of `rect`, held to the rectangle's
    /// last pixel row and column (InputLanding: a device's bottom edge, y = 1, is `rect.maxY`, the row
    /// past the last); with no source to place it on (`.null`), where the pointer is now.
    private func point(_ x: Double, _ y: Double, in rect: CGRect) -> CGPoint {
        if rect.isNull { return pointerNow() }
        return InputLanding.point(x: x, y: y, in: rect, displayScale: displayScale)
    }

    /// Where the Mac's pointer is: read (no permission) on a host that posts; on a synthetic host,
    /// which never reads the real pointer, where its last pointer event went.
    private func pointerNow() -> CGPoint {
        if !dryRun, let location = CGEvent(source: nil)?.location { return location }
        return lastPointerLocation
    }

    private enum Delivery {
        case hid
        case process(pid_t)
    }

    private static func runningPID(_ target: NSRunningApplication?) -> pid_t? {
        guard let target, !target.isTerminated else { return nil }
        return target.processIdentifier
    }

    /// The one place an event reaches the Mac.
    private func post(_ event: CGEvent, delivery: Delivery = .hid) -> Bool {
        guard source != nil else { return false }
        if Self.isKeyboard(event.type) { lastKeyFlags = event.flags.rawValue & (KeyStrokes.capsLock | Self.modifierBits) }
        // Every full-desktop pointer or scroll post, including the watchdog's closing wheel, drops a
        // parked horizontal wheel here. Keys do not move that pointer. A dry run still drops it.
        if case .hid = delivery, ScopedWheelScroll.isForeignPointer(event.type) { onForeignPointer() }
        if dryRun {
            if testLog { logTest(event) }
            Stats.shared.bump("in.dry")
            return false
        }
        switch delivery {
        case .hid:
            event.post(tap: .cghidEventTap)
        case .process(let pid):
            event.postToPid(pid)
        }
        return true
    }

    private static func isKeyboard(_ type: CGEventType) -> Bool { type == .keyDown || type == .keyUp || type == .flagsChanged }

    /// TEST ONLY: one line for an event a dry run would have posted (`testLog`).
    private func logTest(_ event: CGEvent) {
        let what: String
        switch event.type {
        case .keyDown, .keyUp, .flagsChanged:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let repeated = event.type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            what = "key \(key) " + (repeated ? "repeat" : event.type == .keyDown ? "down" : event.type == .keyUp ? "up" : "flags changed")
            print("Test input: \(what) (\(KeyStrokes.names(lastKeyFlags)))")
            return
        case .mouseMoved: what = "pointer move"
        case .leftMouseDown: what = "left mouse down"
        case .leftMouseUp: what = "left mouse up"
        case .leftMouseDragged: what = "left mouse drag"
        case .rightMouseDown: what = "right mouse down"
        case .rightMouseUp: what = "right mouse up"
        case .rightMouseDragged: what = "right mouse drag"
        case .scrollWheel: what = Self.scrollTestText(event)
        case Self.gestureEventType:
            // A pinch or a turn (`postGesture`): its value, its phase (1 began, 2 changed, 4 ended) and where.
            let rotate = event.getIntegerValueField(Self.gestureSubtypeField) == Self.subtype(.rotate)
            what = rotate ? "rotate \(event.getDoubleValueField(Self.rotationField))"
                : "magnify \(event.getDoubleValueField(Self.magnificationField))"
            print("Test input: \(what) (phase \(event.getIntegerValueField(Self.gesturePhaseField))) "
                  + "at \(Int(event.location.x.rounded())),\(Int(event.location.y.rounded()))")
            return
        case .tabletProximity:
            print("Test input: pen \(event.getIntegerValueField(.tabletProximityEventEnterProximity) != 0 ? "enters" : "leaves")")
            return
        default: what = "event \(event.type.rawValue)"
        }
        // A button's event says where it goes: a button's up with no source goes where the pointer is.
        // So does a scroll event: the window under its location is the one it scrolls, every event of
        // a gesture (`postScroll`).
        let placed = event.type != .mouseMoved
        let at = placed ? " at \(Int(event.location.x.rounded())),\(Int(event.location.y.rounded()))" : ""
        // A pen's point says its pressure and tilt, as the event carries them, and how far back the stroke
        // clock timed it (PenClock: a point of a stroke whose samples came in a burst is timed as drawn).
        var pen = ""
        if event.type != .scrollWheel, event.getIntegerValueField(.mouseEventSubtype) == Int64(CGEventMouseSubtype.tabletPoint.rawValue) {
            pen = String(format: " pen %.3f tilt %.2f,%.2f", event.getDoubleValueField(.tabletEventPointPressure),
                         event.getDoubleValueField(.tabletEventTiltX), event.getDoubleValueField(.tabletEventTiltY))
            if event.timestamp != 0 {
                let back = (Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) - Double(event.timestamp)) / 1_000_000
                pen += String(format: ", timed %.1f ms back", max(back, 0))
            }
        }
        print("Test input: \(what) (\(KeyStrokes.names(event.flags.rawValue)))\(at)\(pen)")
    }

    /// TEST ONLY: a scroll event as the log gives it, "scroll dy 12 dx 0, gesture changed": its point
    /// deltas, vertical first as the event's axes are (`postScroll`'s wheel1 and wheel2, the device's dy
    /// and dx in points: positive moves the content down or right), and where it is in a gesture: its
    /// scroll phase (began, changed, ended), its momentum phase (the coast's begin, continue, end), or
    /// neither (a wheel's plain delta).
    private static func scrollTestText(_ event: CGEvent) -> String {
        let dy = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let dx = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let phase: String
        switch (event.getIntegerValueField(.scrollWheelEventScrollPhase), event.getIntegerValueField(.scrollWheelEventMomentumPhase)) {
        case (Int64(CGScrollPhase.began.rawValue), _): phase = "gesture began"
        case (Int64(CGScrollPhase.changed.rawValue), _): phase = "gesture changed"
        case (Int64(CGScrollPhase.ended.rawValue), _): phase = "gesture ended"
        case (_, Int64(CGMomentumScrollPhase.begin.rawValue)): phase = "coast began"
        case (_, Int64(CGMomentumScrollPhase.continuous.rawValue)): phase = "coast"
        case (_, Int64(CGMomentumScrollPhase.end.rawValue)): phase = "coast ended"
        case (0, 0): phase = "wheel"
        case (let scroll, let momentum): phase = "phase \(scroll)/\(momentum)"
        }
        return "scroll dy \(dy) dx \(dx), \(phase)"
    }

    /// TEST ONLY: SILL_TEST_INPUT_LOG, read once at the coordinator's start. "1" on a synthetic host
    /// (which posts nothing) turns the log on; anything else, or any other host, is ignored with one
    /// line. Nothing prints without the variable.
    static func testInputLog(synthetic: Bool, environment env: [String: String]) -> (on: Bool, line: String?) {
        guard let value = env["SILL_TEST_INPUT_LOG"], !value.isEmpty else { return (false, nil) }
        guard synthetic else { return (false, "SILL_TEST_INPUT_LOG ignored: only a --synthetic host takes it.") }
        guard value == "1" else { return (false, "SILL_TEST_INPUT_LOG=\(value) ignored: 1 turns it on.") }
        return (true, "Test input log: each event this host would post is printed; a --synthetic host posts none.")
    }

    // MARK: A pinch and a turn (PinchGestures)

    /// The trackpad's magnify and rotate gestures have no public CGEvent constructor. Each is the window
    /// server's gesture event (NSEventTypeGesture, 29) with its subtype (8 magnify, 5 rotate), its value
    /// (field 113, the magnification; field 114, the turn in degrees) and a phase around it (field 132:
    /// 1 began, 2 changed, 4 ended), the fields AppKit reads for `NSEvent.magnification` and
    /// `NSEvent.rotation`: private numbers, as `SymbolicHotKeys` and the virtual display are private API.
    /// The magnify's were tried by the PR's author on macOS 27.2 (Maps, Safari, Figma); the rotate's are
    /// the same table's and wait for a device test (docs/steps/2026-11-19-ready-261.md).
    private static let gestureEventType = CGEventType(rawValue: 29)!
    private static let gestureSubtypeField = CGEventField(rawValue: 110)!
    private static let magnificationField = CGEventField(rawValue: 113)!
    private static let rotationField = CGEventField(rawValue: 114)!
    private static let gesturePhaseField = CGEventField(rawValue: 132)!
    private static func subtype(_ kind: PinchGestures.Kind) -> Int64 { kind == .magnify ? 8 : 5 }
    private static func phaseValue(_ phase: PinchPhase) -> Int64 {
        switch phase { case .began: return 1; case .changed: return 2; case .ended: return 4 }
    }
    /// What a device's pinch and turn have open on the Mac, and where (PinchGestures, pure).
    private var pinches = PinchGestures()
    private var pinchWatchdog: Task<Void, Never>?

    /// One event of a device's pinch or turn: the pointer under it first when it begins, then its gesture
    /// event, every event of one gesture where it began (PinchGestures).
    private func pinch(_ kind: PinchGestures.Kind, _ phase: PinchPhase, at location: CGPoint, value: Double) {
        Stats.shared.bump("in.pinchPhase")
        let step = pinches.apply(kind, phase, value: value, at: location, pointer: pointerNow())
        for p in step.ending { postGesture(p) }
        if let to = step.movePointerTo { pointer(.move, at: to) }
        for p in step.posts { postGesture(p) }
        rearmPinchWatchdog()
    }

    private func postGesture(_ p: PinchGestures.Post) {
        guard let event = CGEvent(source: source) else { return }
        event.type = Self.gestureEventType
        event.location = p.at
        event.setIntegerValueField(Self.gestureSubtypeField, value: Self.subtype(p.kind))
        event.setIntegerValueField(Self.gesturePhaseField, value: Self.phaseValue(p.phase))
        event.setDoubleValueField(p.kind == .magnify ? Self.magnificationField : Self.rotationField, value: p.value)
        watch?.sillMoved(to: p.at)   // before the post, as every pointer and scroll event (`watch`)
        lastPointerLocation = p.at
        if post(event) { Stats.shared.bump(p.kind == .magnify ? "in.magnify" : "in.rotate") }
    }

    /// `PinchGestures.idleTimeout` with no event while a gesture is open: it ends there (a device that
    /// dropped off mid-pinch). Main actor, inherited from this method, as the scroll watchdog's.
    private func rearmPinchWatchdog() {
        pinchWatchdog?.cancel()
        guard pinches.isOpen else { pinchWatchdog = nil; return }
        pinchWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(PinchGestures.idleTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.pinches.isOpen else { return }
            for p in self.pinches.idle() { self.postGesture(p) }
            Stats.shared.bump("in.pinchTimeout")
        }
    }

    // MARK: Pointer

    var isDragging: Bool { left.isDown || right.isDown }

    func ownsStageDrag(from device: KeyStrokes.Device, epoch: UUID) -> Bool {
        let button = left.isDown ? left : right
        return StageCaptureWindows.allowsDrag(from: device, owner: button.owner, sameCapture: button.stageEpoch == epoch)
    }

    /// End the departing capture's presses at the pointer and invalidate its scroll callbacks.
    func retireCaptureInput() {
        if left.isDown, left.rejectedDowns.retireCapturePress(owner: left.owner, capture: left.stageEpoch) {
            pointer(.leftUp, at: pointerNow())
            left.lastDownAt = -1_000
        }
        if right.isDown, right.rejectedDowns.retireCapturePress(owner: right.owner, capture: right.stageEpoch) {
            pointer(.rightUp, at: pointerNow())
            right.lastDownAt = -1_000
        }
        if scrollEpoch != nil { bindScroll(to: nil, authorization: nil) }
    }

    func settleStalePointerUp(_ event: InputEvent, from device: KeyStrokes.Device,
                              arrived: StageActionFence, live: StageActionFence,
                              successorOf: ((KeyStrokes.Device) -> Bool)?) {
        guard case .pointer(let action, _, _, _) = event, action == .leftUp || action == .rightUp else { return }
        let held = action == .leftUp ? left : right
        if held.stageEpoch == nil, let pressed = held.ordinaryAdmission, let owner = held.owner,
           live.ownsUnreplacedPress(pressed: pressed, released: arrived),
           owner == device || successorOf?(owner) == true {
            pointer(action, at: pointerNow())
        } else {
            discardPointerUp(event, from: device, successorOf: successorOf)
        }
    }

    func discardPointerUp(_ event: InputEvent, from device: KeyStrokes.Device,
                          successorOf: ((KeyStrokes.Device) -> Bool)? = nil) {
        switch event {
        case .pointer(.leftUp, _, _, _): left.rejectedDowns.discardUp(from: device, successorOf: successorOf)
        case .pointer(.rightUp, _, _, _): right.rejectedDowns.discardUp(from: device, successorOf: successorOf)
        default: break
        }
    }

    func rejectPointerDown(_ event: InputEvent, from device: KeyStrokes.Device) {
        switch event {
        case .pointer(.leftDown, _, _, _): left.rejectedDowns.rejected(device)
        case .pointer(.rightDown, _, _, _): right.rejectedDowns.rejected(device)
        default: break
        }
    }

    /// `device`: whose input it is (nil for the host's own let-go at its end, `releaseAll`); a button's
    /// down makes it the button's owner until its up.
    /// `pen`: the event is an Apple Pencil's point and carries a tablet pen's pressure and tilt
    /// (PenEvents.stamp); everything else about it is the mouse event kind 8 posts, but its button,
    /// which is the pen's own (`penButton`): its move is a drag exactly while its tip is down, as
    /// Sidecar posts a Pencil's, whatever kind 8's buttons are doing.
    /// `tablet`: kind 8's own pen fields (InputEvent.pointer's `pen`, PenTablet.point): the event is
    /// the mouse event it always was, its button the ordinary left one, with the tablet point stamped
    /// on it; its move is a drag while the tip is down and a move while it is up.
    /// `time`: a pen's point of a stroke, timed by the stroke clock (PenClock), in seconds on the event
    /// clock; nil leaves the event the time macOS gives it as it is posted.
    @discardableResult
    private func pointer(_ action: PointerAction, at location: CGPoint, from device: KeyStrokes.Device? = nil,
                         stageEpoch: UUID? = nil, ordinaryAdmission: StageActionFence? = nil,
                         pen: PenPoint? = nil, tablet: PenPoint? = nil,
                         time: Double? = nil, delivery: Delivery = .hid) -> Bool {
        var type: CGEventType
        var button: CGMouseButton
        var clicks: Int64 = 1

        switch action {
        case .move where pen != nil:
            type = pen?.tipDown == true ? .leftMouseDragged : .mouseMoved; button = .left; clicks = penButton.clicks
        case .leftDown where pen != nil:
            beginClick(&penButton, at: location, by: device, stageEpoch: stageEpoch, ordinaryAdmission: ordinaryAdmission)
            type = .leftMouseDown; button = .left; clicks = penButton.clicks
        case .leftUp where pen != nil:
            penButton.isDown = false
            type = .leftMouseUp; button = .left; clicks = penButton.clicks
        case .move:
            // A move with a button held is a drag; sending .mouseMoved instead would break
            // text selection and window dragging.
            if left.isDown { type = .leftMouseDragged; button = .left; clicks = left.clicks }
            else if right.isDown { type = .rightMouseDragged; button = .right; clicks = right.clicks }
            else { type = .mouseMoved; button = .left }
        case .leftDown:
            type = .leftMouseDown; button = .left
        case .leftUp:
            type = .leftMouseUp; button = .left; clicks = left.clicks   // the up carries the down's count
        case .rightDown:
            type = .rightMouseDown; button = .right
        case .rightUp:
            type = .rightMouseUp; button = .right; clicks = right.clicks
        }

        // Kind 8's pen fields: a tipped move is a left drag, a hover a move, as kind 45's pen posts.
        // The button stays the ordinary left one, below, unless only the right button is held: a
        // Galaxy stylus's side button sends a right down and then moves that still carry pen, and
        // those stay right drags. The pen fields never change which button owns the drag.
        if let tablet, action == .move, !(right.isDown && !left.isDown) {
            type = tablet.tipDown ? .leftMouseDragged : .mouseMoved
            button = .left
            clicks = tablet.tipDown && left.isDown ? left.clicks : 1
        }

        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: location, mouseButton: button) else { return false }
        event.flags = effectiveMouseFlags()
        if pen == nil && action == .leftDown {
            left.releaseTarget = pointerTarget(at: location)
            beginClick(&left, at: location, by: device, stageEpoch: stageEpoch, ordinaryAdmission: ordinaryAdmission)
            clicks = left.clicks
        } else if action == .rightDown {
            right.releaseTarget = pointerTarget(at: location)
            beginClick(&right, at: location, by: device, stageEpoch: stageEpoch, ordinaryAdmission: ordinaryAdmission)
            clicks = right.clicks
        }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: clicks) }
        // One synthetic "finger": a constant event number keeps a down/drag/up sequence coherent.
        event.setIntegerValueField(.mouseEventNumber, value: 0)
        if let pen { PenEvents.stamp(event, with: pen) } else if let tablet { PenEvents.stamp(event, with: tablet) }
        if let time { event.timestamp = PenClock.timestamp(time) }
        if case .hid = delivery {
            watch?.sillMoved(to: location)   // before the post (see `watch`); a dry run moves the scripted pointer
            lastPointerLocation = location
        }
        let posted = post(event, delivery: delivery)
        if posted { Stats.shared.bump(pen == nil ? "in.pointer" : "in.pen") }
        guard posted || dryRun else { return false }
        if pen == nil && action == .leftUp { left.endClick() }
        if action == .rightUp { right.endClick() }
        return true
    }

    private func pointerTarget(at location: CGPoint) -> NSRunningApplication? {
        guard !dryRun else { return nil }
        var element: AXUIElement?
        var pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(location.x), Float(location.y), &element) == .success,
              let element, AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    // MARK: Apple Pencil

    /// The Pencil as a tablet pen (docs/pencil-pressure-plan.md §4): what is in range, whose tip is
    /// down. PenTablet decides; `perform` posts.
    private var penTablet = PenTablet()
    /// The stroke clock (PenClock, from pull request #381): a stroke's events timed by the Pencil's own
    /// spacing.
    private var penClock = PenClock()
    /// TEST ONLY (`SILL_TEST_PEN_CLOCK=arrival`, PenClock.mode, read by every host): no stroke clock,
    /// every event timed as it is posted, so the two can be compared in drawing apps.
    var penClockArrival = false
    /// Waits out the pen's last message, then lets it leave (`PenTablet.idleLeave`).
    private var penIdle: Task<Void, Never>?

    /// One device's pen message (kind 45), already `checked()`. `rect` as for `apply`: `.null` for
    /// one with nowhere to land that still goes (`penStillGoes`).
    func pen(_ input: PenInput, in rect: CGRect, from device: KeyStrokes.Device) {
        if !dryRun { remindAboutAccessibilityIfNeeded() }
        perform(penTablet.take(input, from: device, now: CFAbsoluteTimeGetCurrent()), in: rect, from: device)
        armPenIdle()
    }

    /// Whether a pen message with nowhere to land still goes (PenTablet.stillGoes): the up of the
    /// pen's tip, and a leave.
    func penStillGoes(_ input: PenInput) -> Bool { PenTablet.stillGoes(input, tipDown: penTablet.tipDown) }

    /// A down the pen posted has not had its up: its moves are a drag (PenTablet.stagePresses).
    var penTipDown: Bool { penTablet.tipDown }

    private func perform(_ posts: [PenTablet.Post], in rect: CGRect, from device: KeyStrokes.Device? = nil) {
        for item in posts {
            switch item {
            case .enter, .leave:
                guard let event = PenEvents.proximity(entering: item == .enter, source: source) else { continue }
                event.location = pointerNow()
                if post(event) { Stats.shared.bump("in.penProximity") }
            case .move(let place, let pen):
                pointer(.move, at: point(place.x, place.y, in: rect), from: device, pen: pen,
                        time: pen.tipDown ? strokeTime(pen) : nil)
            case .down(let place, let pen):
                pointer(.leftDown, at: point(place.x, place.y, in: rect), from: device, pen: pen,
                        time: penClockArrival ? nil : penClock.down(pen, now: Self.eventClock()))
            case .up(let place, let pen):
                pointer(.leftUp, at: place.map { point($0.x, $0.y, in: rect) } ?? pointerNow(), from: device, pen: pen,
                        time: strokeTime(pen))
                penClock.end()
            }
        }
    }

    /// A point of the stroke under way, by the stroke clock (nil: timed as posted).
    private func strokeTime(_ pen: PenPoint) -> Double? {
        penClockArrival ? nil : penClock.during(pen, now: Self.eventClock())
    }

    /// Now on the event clock, in seconds: the Mac's time since it started, which AppKit reads a
    /// CGEvent's timestamp in (as nanoseconds; PenClock).
    private static func eventClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 }

    /// One task while the pen is in range with its tip up: it sleeps until the pen's last message
    /// is `idleLeave` old, then posts its leave. A message meanwhile only moves the time it waits
    /// for; with the tip down there is nothing to wait for, and the next message arms it again.
    private func armPenIdle() {
        guard penIdle == nil, penTablet.leavesIn(now: CFAbsoluteTimeGetCurrent()) != nil else { return }
        penIdle = Task { [weak self] in
            while let self, let wait = self.penTablet.leavesIn(now: CFAbsoluteTimeGetCurrent()) {
                if wait <= 0 {
                    self.perform(self.penTablet.idle(now: CFAbsoluteTimeGetCurrent()), in: .null)
                    break
                }
                try? await Task.sleep(for: .seconds(wait))
            }
            self?.penIdle = nil
        }
    }

    /// Whether this input is the up of a key or a button the Mac has down, which still goes when the
    /// input has nowhere to land (DroppedInput, StreamCoordinator): its down was posted, its up has
    /// not been.
    func isUpOfSomethingDown(_ event: InputEvent) -> Bool {
        DroppedInput.stillGoes(event, keyDown: keys.isDown, leftDown: left.isDown, rightDown: right.isDown)
    }

    /// Whether this input of `device`, a device the Mac no longer serves (its pairing removed, Remote
    /// Access or internet access off, Require pairing on) or one that has left, is the up of a key or a
    /// button it pressed and the Mac still has down: the only input of it that still goes
    /// (RevokedInput, StreamCoordinator), a button's where the pointer is (`.null`).
    func releasesWhatItHolds(_ event: InputEvent, from device: KeyStrokes.Device) -> Bool {
        RevokedInput.stillGoes(event, from: device, keyOwner: { keys.down[$0] },
                               leftOwner: left.isDown ? left.owner : nil, rightOwner: right.isDown ? right.owner : nil)
    }

    private func beginClick(_ state: inout ButtonState, at location: CGPoint, by device: KeyStrokes.Device?,
                            stageEpoch: UUID?, ordinaryAdmission: StageActionFence?) {
        let now = CFAbsoluteTimeGetCurrent()
        let moved = hypot(location.x - state.lastDownPoint.x, location.y - state.lastDownPoint.y)
        if now - state.lastDownAt <= Self.multiClickInterval && moved <= Self.multiClickSlop {
            state.clicks += 1            // 2 = double-click, 3 = triple, and on up from there
        } else {
            state.clicks = 1
        }
        state.isDown = true
        state.owner = device
        state.stageEpoch = stageEpoch
        state.ordinaryAdmission = ordinaryAdmission
        if let device { state.rejectedDowns.clear(device) }
        state.ownerOnly = stageEpoch != nil || state.rejectedDowns.hasPendingPresses
        state.lastDownAt = now
        state.lastDownPoint = location
    }

    // MARK: Scroll

    /// `dx`/`dy` are already in points of the source rectangle, with the protocol's natural sign:
    /// positive dy means the content should move down the screen.
    ///
    /// That matches kCGScrollWheelEventDeltaAxis1 as-is: a positive axis-1 delta is "scroll up",
    /// i.e. the viewport moves toward the top of the document and the content slides down — the
    /// same result as a natural-scrolling trackpad swipe downwards. Axis 2 works the same way
    /// (positive scrolls left, so the content slides right), so neither value is negated. The
    /// system's natural-scrolling preference flips the hardware driver's deltas, not ours, so a
    /// synthetic event means the same thing whichever way the Mac is set.
    ///
    /// Inside a gesture the delta is stamped with the phase the Mac expects from a trackpad (see
    /// `ScrollState`); outside one it goes out exactly as before, a bare pixel wheel event.
    private func scroll(at location: CGPoint, dx: Double, dy: Double) {
        // The wheel fields are whole points. Carry the rounding remainder into the next event, or
        // a slow drag (and the end of every momentum tail) made of sub-point steps scrolls nothing.
        // Int(Double) traps on NaN, infinity and anything past Int's range, so a malformed delta
        // from the wire is dropped and a huge one clamped before converting.
        guard dx.isFinite, dy.isFinite else { return }
        let limit = Double(Int32.max)
        let exact = CGPoint(x: dx + scrollRemainder.x, y: dy + scrollRemainder.y)
        let wheel1 = min(max(exact.y.rounded(), -limit), limit)
        let wheel2 = min(max(exact.x.rounded(), -limit), limit)
        scrollRemainder = CGPoint(x: exact.x - wheel2, y: exact.y - wheel1)
        if abs(scrollRemainder.x) >= 1 || abs(scrollRemainder.y) >= 1 { scrollRemainder = .zero }  // after a clamp
        let w1 = Int32(wheel1), w2 = Int32(wheel2)

        switch scrollState {
        case .idle:
            postScroll(at: location, wheel1: w1, wheel2: w2, phase: nil, momentum: nil)
        case .gesture(let begun):
            postScroll(at: location, wheel1: w1, wheel2: w2,
                       phase: begun ? .changed : .began, momentum: nil)
            scrollState = .gesture(begun: true)
        case .momentum(let begun):
            postScroll(at: location, wheel1: w1, wheel2: w2,
                       phase: nil, momentum: begun ? .continuous : .begin)
            scrollState = .momentum(begun: true)
        }
        lastScrollLocation = location
        rearmScrollWatchdog()
        if !dryRun { Stats.shared.bump("in.scroll") }
    }

    /// Where the scroll gesture in progress is. One at a time: the client has one scroll surface
    /// in use, and its gestures never overlap (it ends momentum before beginning a new gesture).
    ///
    /// A Mac trackpad scroll is not a stream of wheel ticks but a phased gesture, and AppKit keys
    /// its behaviour off the phases: it rubber-bands past an edge only while a gesture is under
    /// way, springs back on Ended unless momentum follows, and treats momentum events as the
    /// coast after lift-off. The client brackets its deltas with `.scrollGesture` messages; this
    /// turns them into the phase fields:
    ///
    ///   began          → nothing yet; the first delta goes out as kCGScrollPhaseBegan (1)
    ///   deltas         → kCGScrollPhaseChanged (2)
    ///   ended          → one zero-delta event, kCGScrollPhaseEnded (4)
    ///   momentumBegan  → nothing yet; the first delta is kCGMomentumScrollPhaseBegin (1)
    ///   deltas         → kCGMomentumScrollPhaseContinue (2), scroll phase 0
    ///   momentumEnded  → one zero-delta event, kCGMomentumScrollPhaseEnd (3)
    ///
    /// A boundary with no delta inside it (a gesture that never moved) posts nothing, so the Mac
    /// never sees an Ended without its Began.
    private enum ScrollState: Equatable {
        case idle                     // bare wheel deltas: an older client, or a lone tick
        case gesture(begun: Bool)     // fingers down; begun once the Began event is out
        case momentum(begun: Bool)    // fingers up, client-generated coast
    }

    private var scrollState = ScrollState.idle
    private var scrollRemainder = CGPoint.zero
    /// Where the last scroll event went, for the closing event the watchdog posts.
    private var lastScrollLocation = CGPoint.zero
    private var scrollWatchdog: Task<Void, Never>?
    private var scrollEpoch: UUID?
    /// The device whose scroll opened the phase in flight: only its release ends that scroll.
    /// Another device leaving must neither end it nor discard its remainder.
    private var scrollOwner: KeyStrokes.Device?
    private var scrollAuthorization: ((CGPoint) -> Bool)?

    private func bindScroll(to epoch: UUID?, authorization: ((CGPoint) -> Bool)?,
                            owner: KeyStrokes.Device? = nil, starting: Bool = false) {
        if scrollEpoch != epoch {
            scrollWatchdog?.cancel()
            scrollWatchdog = nil
            scrollState = .idle
            scrollRemainder = .zero
            scrollEpoch = epoch
            scrollOwner = nil
        }
        // The opener owns the cleanup. A device that merely continues an open phase (or sends a
        // lone tick into it) does not take it over from the one that must still close it.
        if starting || scrollState == .idle || scrollOwner == nil { scrollOwner = owner }
        scrollAuthorization = authorization
    }

    /// A gesture or coast whose closing message never comes (the client dropped off mid-scroll)
    /// would leave the Mac's content stretched past its edge indefinitely. If a gesture goes this
    /// long with no traffic it is closed here. Fingers resting mid-scroll send nothing, so the
    /// gesture limit is generous; momentum ticks at 60 Hz, so a half-second gap means it died.
    private static let gestureIdleTimeout: Double = 2
    private static let momentumIdleTimeout: Double = 0.5

    private func scrollGesture(_ phase: ScrollPhase, at location: CGPoint) {
        Stats.shared.bump("in.scrollPhase")
        switch phase {
        case .began:
            closeScroll(at: location)   // defensive: anything still open ends first
            scrollState = .gesture(begun: false)
            scrollRemainder = .zero
        case .ended:
            if case .gesture(begun: true) = scrollState {
                postScroll(at: location, wheel1: 0, wheel2: 0, phase: .ended, momentum: nil)
            }
            scrollState = .idle
        case .momentumBegan:
            closeScroll(at: location)
            scrollState = .momentum(begun: false)
        case .momentumEnded:
            if case .momentum(begun: true) = scrollState {
                postScroll(at: location, wheel1: 0, wheel2: 0, phase: nil, momentum: .end)
            }
            scrollState = .idle
        }
        lastScrollLocation = location
        rearmScrollWatchdog()
    }

    /// Posts the closing event for whatever phase is open, then goes idle.
    private func closeScroll(at location: CGPoint) {
        switch scrollState {
        case .gesture(begun: true):
            postScroll(at: location, wheel1: 0, wheel2: 0, phase: .ended, momentum: nil)
        case .momentum(begun: true):
            postScroll(at: location, wheel1: 0, wheel2: 0, phase: nil, momentum: .end)
        default:
            break
        }
        scrollState = .idle
    }

    private func rearmScrollWatchdog() {
        scrollWatchdog?.cancel()
        let timeout: Double
        switch scrollState {
        case .idle: scrollWatchdog = nil; return
        case .gesture: timeout = Self.gestureIdleTimeout
        case .momentum: timeout = Self.momentumIdleTimeout
        }
        // Main actor, inherited from this method: the state it touches is never shared.
        scrollWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.scrollWentQuiet()
        }
    }

    /// Closes the open phase on the Mac but keeps the gesture's shape, un-begun: if the client
    /// was only resting and deltas resume, they start a fresh Began (or momentum Begin) rather
    /// than continuing a phase the Mac has already seen end.
    private func scrollWentQuiet() {
        let state = scrollState
        closeScroll(at: lastScrollLocation)
        switch state {
        case .gesture: scrollState = .gesture(begun: false)
        case .momentum: scrollState = .momentum(begun: false)
        case .idle: break
        }
        Stats.shared.bump("in.scrollTimeout")
    }

    /// One scroll-wheel CGEvent. With neither phase set it is the plain pixel wheel event this
    /// injector always sent; with either, the trackpad fields go on top.
    ///
    /// What the pixel-unit constructor already fills in (checked by reading the fields back):
    /// IsContinuous = 1, PointDeltaAxis1/2 = wheel1/2, DeltaAxis1/2 = a line count, and
    /// FixedPtDeltaAxis1/2 = the same motion in *lines* (pixels / 10, 16.16 fixed point — 7 px
    /// reads back as 0.7). So:
    ///   • IsContinuous and PointDelta are set explicitly anyway: they are what makes this a
    ///     precise trackpad scroll to AppKit (`hasPreciseScrollingDeltas`, `scrollingDeltaY`), and
    ///     the gesture must not depend on a constructor default.
    ///   • FixedPtDelta is deliberately left as the constructor made it. It backs NSEvent's legacy
    ///     line-based `deltaY`; writing the point deltas there would inflate that tenfold for
    ///     every app still reading it. (`setDoubleValueField` would do the 16.16 conversion if it
    ///     ever needs setting — CGEventField exposes all of these in Swift, nothing is missing.)
    private func postScroll(at location: CGPoint, wheel1: Int32, wheel2: Int32,
                            phase: CGScrollPhase?, momentum: CGMomentumScrollPhase?) {
        guard scrollAuthorization?(location) != false,
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: wheel1, wheel2: wheel2, wheel3: 0) else { return }
        event.flags = effectiveMouseFlags()
        // A scroll event carries its own location; without it the scroll lands wherever the
        // cursor happens to be rather than under the client's finger. Every event, the closing
        // zero-delta ones included, so the whole gesture is routed to the same window.
        event.location = location
        if phase != nil || momentum != nil {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(wheel1))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(wheel2))
            // Exactly one of the two is non-zero: momentum events carry scroll phase 0.
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum?.rawValue ?? 0))
        }
        // Whether a scroll event posted with a location moves the cursor is not known: the note
        // comes first either way (see `watch`).
        watch?.sillMoved()
        _ = post(event)
    }

    // MARK: Text

    /// `authorization`, when the caller has one, is read again before each character after the
    /// first: Return or Tab (or the target app itself) can move focus mid-string, and the rest of
    /// the text must never continue into whatever now has it.
    private func type(_ string: String, from device: KeyStrokes.Device, authorization: (() -> Bool)? = nil) {
        // A device types text with none of its modifier keys down: any it still holds goes up first
        // (KeyStrokes.text), as the characters carry no flags either. Its characters are keys pressed
        // after the held one, which stops repeating (KeyRepeat).
        post(keys.text(from: device))
        stopRepeating()
        for (index, character) in string.enumerated() {
            // The first character was authorized just before this call; every later one is checked
            // again, so a focus change partway through stops the delivery on uncertainty.
            if index > 0, authorization?() == false {
                Stats.shared.bump("in.textStopped")
                break
            }
            switch TypedText.step(for: character) {
            case .returnKey: tap(virtualKey: 36)        // Return ("\n", "\r", "\r\n")
            case .tabKey: tap(virtualKey: 48)           // Tab
            case .backspaceKey: tap(virtualKey: 51)     // Delete (backspace)
            case .unicode(let units):
                // Virtual key 0 with a Unicode string: the character arrives whatever the Mac's
                // keyboard layout is, which is what a software keyboard on the phone means.
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { continue }
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                // No modifiers, explicitly: the character carries its own case, and an event made
                // from this source after a ⌘Space (the Spotlight key) could otherwise inherit ⌘,
                // which Spotlight's field ignores (typing into Spotlight did nothing, 2026-09-23).
                down.flags = []
                up.flags = []
                _ = post(down)
                _ = post(up)
            }
            if !dryRun { Stats.shared.bump("in.text") }
        }
    }

    private func tap(virtualKey: CGKeyCode) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: down) else { continue }
            event.flags = []       // plain Return, Tab, Delete: never a leftover modifier
            _ = post(event)
        }
    }

    // MARK: Keys

    /// Which Mac key each device key is, the flags each event carries, and the keys down (KeyStrokes,
    /// pure): a key's up leaves only the modifiers still held, and pointer events use the held keys.
    private var keys = KeyStrokes()
    /// An entry records a posted down even when its app could not be resolved.
    private var keyReleaseTargets: [CGKeyCode: NSRunningApplication?] = [:]

    private func key(hidUsage: UInt16, down: Bool, modifiers: UInt64, from device: KeyStrokes.Device,
                     repeatAuthorization: (() -> Bool)?) {
        guard let strokes = keys.key(usage: hidUsage, down: down, modifiers: modifiers, from: device) else {
            Stats.shared.bump("in.unknownKey")
            return
        }
        post(strokes, by: device, repeatAuthorization: repeatAuthorization)
    }

    /// Posts KeyStrokes' events in order, each made from `source` with exactly its flags (a modifier's
    /// own keycode makes a flags-changed event), and has each up checked a quarter of a second later
    /// (KeyUpCheck: the table read just before each down, a read that needs no permission). Each is
    /// told to the repeat (KeyRepeat.posted), `device`'s key down with the Mac's settings now: the
    /// held key repeats, and stops at its up.
    private func post(_ strokes: [KeyStroke], letGo: Bool = false, by device: KeyStrokes.Device? = nil,
                      repeatAuthorization: (() -> Bool)? = nil) {
        defer { if !strokes.isEmpty { repeatChanged() } }
        for stroke in strokes {
            let previous = repeating.held
            repeating.posted(virtualKey: stroke.virtualKey, down: stroke.down, flags: stroke.flags, by: device,
                             at: Self.clock(), timing: stroke.down ? Self.macTiming() : nil)
            if let held = repeating.held {
                if held.device != previous?.device || held.virtualKey != previous?.virtualKey
                    || held.pressedAt != previous?.pressedAt {
                    self.repeatAuthorization = repeatAuthorization
                }
            } else {
                self.repeatAuthorization = nil
            }
            _ = postKeyStroke(stroke, letGo: letGo, recordTarget: device != nil)
        }
    }

    private func postKeyStroke(_ stroke: KeyStroke, letGo: Bool, recordTarget: Bool = false,
                               delivery: Delivery = .hid) -> Bool {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: stroke.virtualKey, keyDown: stroke.down) else { return false }
        event.flags = CGEventFlags(rawValue: stroke.flags)
        let target = stroke.down && recordTarget && !dryRun ? NSWorkspace.shared.frontmostApplication : nil
        // A dry run reads no table: what it would hold is the last event's flags, none of them the Mac's own.
        let table = stroke.down && !dryRun ? CGEventSource.flagsState(.hidSystemState).rawValue : lastKeyFlags
        let check = upCheck.posting(stroke, table: table, posted: lastKeyFlags)
        let posted = post(event, delivery: delivery)
        guard posted || dryRun else { return false }
        if posted {
            Stats.shared.bump(letGo ? "in.keyLetGo" : "in.key")
            if !stroke.down {
                keyReleaseTargets.removeValue(forKey: stroke.virtualKey)
            } else if recordTarget {
                keyReleaseTargets[stroke.virtualKey] = .some(target)
            }
        }
        if let check {
            if dryRun {
                _ = upCheck.read(check.id, table: lastKeyFlags, posted: lastKeyFlags, held: stroke.flags)
                if testLog { print("Test input: key \(stroke.virtualKey) up: the table read again in 0.25 s for \(KeyStrokes.names(check.cleared))") }
            } else {
                checkKeyModifiersLeft(check.id, key: stroke.virtualKey)
            }
        }
        return true
    }

    /// Carry a drag and any refused presses across an authenticated route move.
    func transferButtons(from device: KeyStrokes.Device, to successor: KeyStrokes.Device) {
        if left.owner == device || right.owner == device {
            silenceActivity[successor] = max(silenceActivity[device] ?? 0, silenceActivity[successor] ?? 0)
        }
        if left.owner == device { left.owner = successor }
        if right.owner == device { right.owner = successor }
        left.rejectedDowns.transfer(from: device, to: successor)
        right.rejectedDowns.transfer(from: device, to: successor)
    }

    /// A device left: every key it still holds down goes up (KeyStrokes.release), so a key or a
    /// modifier whose up it never sent (its connection ended in between) does not stay down on the
    /// Mac and make the next click a ⌘-click. Counted, `in.keyLetGo`, when posted. With
    /// `revoked` true, also let go of buttons still owned by this connection, where the pointer is
    /// (RevokedInput.buttonsLetGo), or every later move would be a drag.
    func releaseKeys(of device: KeyStrokes.Device, revoked: Bool = false) {
        post(keys.release(device), letGo: true)
        perform(penTablet.deviceLeft(device), in: .null)   // its pen's button up, the pen out of range
        for action in RevokedInput.buttonsLetGo(by: device, revoked: revoked, leftOwner: left.isDown ? left.owner : nil,
                                                rightOwner: right.isDown ? right.owner : nil) {
            pointer(action, at: pointerNow())
        }
        left.rejectedDowns.clear(device)
        right.rejectedDowns.clear(device)
        // A scroll in flight is input too, but only the scroll this device owns: close its
        // phase, then drop its watchdog, epoch and authorization so a delayed delta can never
        // land after the grant is gone. Another device's open scroll, remainder and watchdog
        // belong to its own grant and stay.
        if scrollOwner == nil || scrollOwner == device {
            scrollWatchdog?.cancel()
            scrollWatchdog = nil
            closeScroll(at: lastScrollLocation)
            scrollState = .idle
            scrollRemainder = .zero
            scrollEpoch = nil
            scrollOwner = nil
            scrollAuthorization = nil
        }
    }

    /// The host is going: a pinch or a turn a device left open ends (PinchGestures.releaseAll), every key
    /// any device holds down goes up (KeyStrokes.releaseAll), then a button still down, where the pointer
    /// is, so nothing a device pressed outlives Sill on the Mac.
    func releaseAll() {
        silenceTask?.cancel()
        silenceTask = nil
        silenceActivity.removeAll()
        for p in pinches.releaseAll() { postGesture(p) }
        pinchWatchdog?.cancel()
        post(keys.releaseAll(), letGo: true)
        stopRepeating()
        perform(penTablet.releaseAll(), in: .null)
        if left.isDown { pointer(.leftUp, at: pointerNow()) }
        if right.isDown { pointer(.rightUp, at: pointerNow()) }
        left.rejectedDowns = .init()
        right.rejectedDowns = .init()
    }

    /// Shift, control, option and command: the modifiers that change a click or a scroll.
    private static let modifierBits = KeyStrokes.shift | KeyStrokes.control | KeyStrokes.option | KeyStrokes.command

    private var hidFlags: UInt64 { dryRun ? 0 : CGEventSource.flagsState(.hidSystemState).rawValue }

    private func effectiveMouseFlags() -> CGEventFlags {
        CGEventFlags(rawValue: keys.heldFlags | (hidFlags & Self.modifierBits))
    }
    /// Each key down on the Mac with the modifiers its down put in the table: what its up should take
    /// out, for `checkKeyModifiersLeft`.
    private var upCheck = KeyUpCheck()
    /// Said once a run: a key's up left modifiers set.
    private var saidKeyModifiersLeft = false

    /// A quarter of a second after a key's up that should have taken modifiers out of the HID state
    /// table (check `id`, KeyUpCheck.posting), the table is read again (a read, no permission): what
    /// it still holds of them, that no key down on the Mac holds and no key posted since carried
    /// (KeyUpCheck.read), is counted, `in.keyModifiersLeft`, and said the first time with the key. A
    /// key's up is meant to put the table back (KeyStrokes, inferred); a device test shows at once if
    /// it does not. As the gestures' chords do (docs/trackpad-gestures-plan.md §7.3, their
    /// `checkModifiersLeft`).
    private func checkKeyModifiersLeft(_ id: Int, key: UInt16) {
        // Main actor, inherited from this method, as the scroll watchdog's.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            let still = self.upCheck.read(id, table: CGEventSource.flagsState(.hidSystemState).rawValue,
                                          posted: self.lastKeyFlags, held: self.keys.heldFlags)
            guard still != 0 else { return }
            Stats.shared.bump("in.keyModifiersLeft")
            guard !self.saidKeyModifiersLeft else { return }
            self.saidKeyModifiersLeft = true
            print("Keys: a quarter of a second after a device's key \(key) came up, this Mac's modifier keys still read "
                  + "\(KeyStrokes.names(still)) (not before it went down); a click or a scroll may act as if they were held "
                  + "until a key is typed.")
        }
    }

    // MARK: Key repeat

    /// The held key that repeats (KeyRepeat, pure): the last key a device pressed, after the Mac's
    /// Delay Until Repeat and at its Key Repeat Rate, until it comes up, another key goes down, its
    /// device goes quiet or leaves, or input has nowhere to land.
    private var repeating = KeyRepeat()
    /// Steps the repeat at the times it names while a key is held (`repeatChanged`): one at a time.
    private var repeatTask: Task<Void, Never>?
    /// The press the task steps for (its key and when it went down): another starts the task afresh.
    private var repeatScheduled: (key: UInt16, pressedAt: Double)?
    /// When a device was last heard from (StreamServer.lastHeard, set by the coordinator; the same
    /// clock as `clock`): a held key repeats only while its device is (KeyRepeat.silence). Unset, as
    /// in the checks' glue, every device counts as heard now.
    var heardFrom: ((KeyStrokes.Device) -> Double?)?
    /// Where a repeat would land now (the coordinator's, KeyRepeat.Landing). Unset: on the source.
    var repeatLanding: (() -> KeyRepeat.Landing)?
    private var repeatAuthorization: (() -> Bool)?
    /// The lock's reading now (the coordinator's: SessionLock's gate; LockPolicy). Off console nothing is
    /// posted but the up of what a device holds down; locked, no gesture's shortcut and no key repeat.
    /// Unset: as ever.
    var lockReading: (() -> LockPolicy.Reading)?

    /// The repeat's clock: seconds of system uptime (StreamServer.lastHeard's).
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    /// The Mac's own Delay Until Repeat and Key Repeat Rate (System Settings › Keyboard), as NSEvent
    /// reads them now (0.5 s and 1/30 s on the Mac this was built on), or nil when they say no repeat.
    private static func macTiming() -> KeyRepeat.Timing? {
        KeyRepeat.timing(delay: NSEvent.keyRepeatDelay, interval: NSEvent.keyRepeatInterval)
    }

    /// No key repeats any more (text, a gesture's shortcut, the host's end; and the coordinator's:
    /// input with nowhere to land, a switch dropping what was held). The key stays down on the Mac
    /// until its up comes.
    func stopRepeating() {
        repeatAuthorization = nil
        repeating.stop()
        repeatChanged()
    }

    /// The held key may have changed (pressed, up, replaced, stopped): the task steps for a new press,
    /// or ends. A modifier's change to the same press needs nothing: each step reads what it carries.
    private func repeatChanged() {
        let now = repeating.held.map { (key: $0.virtualKey, pressedAt: $0.pressedAt) }
        if let now, let was = repeatScheduled, was.key == now.key, was.pressedAt == now.pressedAt { return }
        repeatScheduled = now
        repeatTask?.cancel()
        repeatTask = nil
        guard now != nil else { return }
        if testLog, let held = repeating.held {
            print("Test input: key \(held.virtualKey) repeats after \(String(format: "%.2f", held.timing.delay)) s, every "
                  + "\(String(format: "%.3f", held.timing.interval)) s")
        }
        // Main actor, inherited from this method, as the scroll watchdog's.
        repeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.repeatStep() else { return }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    /// One step of the held key's repeat now (KeyRepeat.step): a repeat posted or not, and how long
    /// until the next; nil when nothing repeats any more.
    private func repeatStep() -> Double? {
        // A locked Mac repeats no key (LockPolicy): the coordinator stops the repeat at the lock, and a
        // step that comes first finds the gate.
        if lockReading?().locked == true {
            repeatAuthorization = nil
            repeating.stop()
            repeatScheduled = nil
            repeatTask = nil
            return nil
        }
        let now = Self.clock()
        var heard: Double? = now
        if let held = repeating.held, let heardFrom { heard = heardFrom(held.device) }
        let landing = repeatLanding?() ?? .lands
        guard repeatAuthorization?() != false else {
            stopRepeating()
            return nil
        }
        switch repeating.step(at: now, heard: heard, landing: landing, holding: keys.heldFlags) {
        case .idle:
            repeatAuthorization = nil
            repeatScheduled = nil
            repeatTask = nil
            return nil
        case .wait(let until):
            return max(0.001, until - now)
        case .post(let virtualKey, let flags, let next):
            postRepeat(virtualKey: virtualKey, flags: flags)
            return max(0.001, next - Self.clock())
        }
    }

    /// The held key's down again with the autorepeat flag (kCGKeyboardEventAutorepeat: NSEvent's
    /// isARepeat), as the Mac's keyboard repeats a key, carrying the flags KeyRepeat gives. Not a new
    /// down: KeyStrokes and the check after its up keep the down they have. `in.keyRepeat`, or in a dry
    /// run `in.dry` and, TEST ONLY, its line.
    private func postRepeat(virtualKey: UInt16, flags: UInt64) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true) else { return }
        event.flags = CGEventFlags(rawValue: flags)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        if post(event) { Stats.shared.bump("in.keyRepeat") }
    }

    // MARK: Held-key silence

    /// Release the presses of each quiet viewer independently of other viewers' traffic.
    private static let heldSilenceTimeout: Double = 3
    private var silenceTask: Task<Void, Never>?
    private var silenceActivity: [KeyStrokes.Device: Double] = [:]

    private var heldDevices: Set<KeyStrokes.Device> {
        Set(keys.down.values).union([left.owner, right.owner].compactMap { $0 })
    }

    private func noteInputForSilence(from device: KeyStrokes.Device) {
        guard left.owner == device || right.owner == device || keys.down.values.contains(device) else {
            silenceActivity.removeValue(forKey: device)
            return
        }
        silenceActivity[device] = Self.clock()
        armSilenceWatchdog(after: Self.heldSilenceTimeout)
    }

    private func armSilenceWatchdog(after delay: Double) {
        guard silenceTask == nil else { return }
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.checkHeldSilence()
        }
    }

    private func checkHeldSilence() {
        silenceTask = nil
        let held = heldDevices
        silenceActivity = silenceActivity.filter { held.contains($0.key) }
        let now = Self.clock()
        var next: Double?
        for device in held {
            // The connection can still be alive while a stationary press produces no input events.
            let last = max(silenceActivity[device] ?? 0, heardFrom?(device) ?? 0)
            let remaining = last + Self.heldSilenceTimeout - now
            if remaining > 0 {
                next = min(next ?? remaining, remaining)
                continue
            }
            var retry = !releaseQuietKeys(of: device)
            if repeating.held?.device == device { stopRepeating() }
            if left.owner == device {
                let delivery = Self.runningPID(left.releaseTarget).map(Delivery.process) ?? .hid
                if pointer(.leftUp, at: pointerNow(), delivery: delivery) {
                    left.rejectedDowns.rejected(device)
                } else {
                    retry = true
                }
            }
            if right.owner == device {
                let delivery = Self.runningPID(right.releaseTarget).map(Delivery.process) ?? .hid
                if pointer(.rightUp, at: pointerNow(), delivery: delivery) {
                    right.rejectedDowns.rejected(device)
                } else {
                    retry = true
                }
            }
            silenceActivity.removeValue(forKey: device)
            if retry { next = min(next ?? Self.heldSilenceTimeout, Self.heldSilenceTimeout) }
        }
        if let next { armSilenceWatchdog(after: max(0.001, next)) }
    }

    /// Keep the usual release order. Commit each up separately so an unposted up still has an
    /// owner, and any later up carries the flags of the modifiers that really remain down.
    private func releaseQuietKeys(of device: KeyStrokes.Device) -> Bool {
        let usages = keys.down.keys.filter { keys.down[$0] == device }
        var plan = keys
        var released = true
        for stroke in plan.release(device) {
            guard let usage = usages.first(where: { KeyStrokes.virtualKeys[$0] == stroke.virtualKey }) else { continue }
            let delivery: Delivery
            if dryRun {
                delivery = .hid
            } else {
                guard let target = keyReleaseTargets[stroke.virtualKey] else { continue }
                if let pid = Self.runningPID(target) {
                    delivery = .process(pid)
                } else if KeyStrokes.modifierKeys[usage] != nil {
                    delivery = .hid
                } else {
                    continue
                }
            }
            var afterUp = keys
            guard let up = afterUp.key(usage: usage, down: false, modifiers: keys.heldFlags, from: device)?.last else { continue }
            if postKeyStroke(up, letGo: true, delivery: delivery) {
                keys = afterUp
            } else {
                released = false
            }
        }
        return released
    }

    // MARK: Gestures

    /// A trackpad gesture's shortcut (kind 28, docs/trackpad-gestures-plan.md §7.3): the key down
    /// with exactly the flags the Mac stored for it (GestureChords), fn included, which the key path
    /// above cannot carry, and the key up. Keycodes 160 and 131 are the Mission Control and
    /// Launchpad keys of Apple keyboards, which no HID usage from a device names. Accessibility, as
    /// all input. The coordinator calls it only on a host that advertises; a dry run posts nothing
    /// here either.
    ///
    /// The key down acts on the shortcut. The key up restores the device-held modifiers and the
    /// Mac's recognized modifier flags from before the chord (`KeyStrokes.chord`).
    /// `checkModifiersLeft` reports if the HID table still holds the chord's modifiers.
    func chord(keyCode: UInt16, flags: UInt64) {
        // No gesture's shortcut at a locked Mac (LockPolicy): the coordinator refuses it first.
        if lockReading?().locked == true { Stats.shared.bump("in.locked"); return }
        if !dryRun { remindAboutAccessibilityIfNeeded() }
        let before = keys.heldFlags | (hidFlags & (GestureChords.modifierBits | KeyStrokes.capsLock))
        let strokes = KeyStrokes.chord(virtualKey: keyCode, flags: flags, before: before)
        // Both made before either is posted, so a key never goes down without its up.
        let events = strokes.compactMap { CGEvent(keyboardEventSource: source, virtualKey: $0.virtualKey, keyDown: $0.down) }
        guard events.count == strokes.count else { return }
        for (event, stroke) in zip(events, strokes) { event.flags = CGEventFlags(rawValue: stroke.flags) }
        let posted = post(events[0])
        _ = post(events[1])
        stopRepeating()                 // the chord is a key pressed after the held one
        guard posted else { return }
        Stats.shared.bump("in.gesture")
        checkModifiersLeft(chord: flags, before: before)
    }

    /// Said once a run: a chord left modifiers set that were not set before it.
    private var saidModifiersLeft = false

    /// A quarter of a second after a posted chord, the HID state table is read again (a read, which
    /// needs no permission): a modifier the chord carried (shift, control, option, command or fn)
    /// that is set now and was not before is counted, `in.gestureModifiersLeft`, and said the first
    /// time. A device test (docs/trackpad-gestures-plan.md §9.5, P2) then shows at once whether the
    /// key up put the table back.
    private func checkModifiersLeft(chord: UInt64, before: UInt64) {
        let carried = chord & GestureChords.modifierBits & ~before
        guard carried != 0 else { return }
        // Main actor, inherited from this method, as the scroll watchdog's.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            let left = CGEventSource.flagsState(.hidSystemState).rawValue & carried
            guard left != 0 else { return }
            Stats.shared.bump("in.gestureModifiersLeft")
            guard !self.saidModifiersLeft else { return }
            self.saidModifiersLeft = true
            print("Gestures: after a gesture's shortcut this Mac's modifier keys still read \(GestureChords.modifierNames(left)) "
                  + "(not before it); a click or a scroll may act as if they were held until a key is typed.")
        }
    }

    // MARK: Accessibility permission

    private static var lastReminder: CFAbsoluteTime = 0

    /// Without Accessibility trust the window server drops every event we post, silently: no
    /// error, no callback, just a cursor that never moves. Ask once at startup, and say plainly
    /// which app has to be ticked (the permission belongs to whatever launched this process).
    static func ensureAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) { return }
        print("""
        Input needs Accessibility permission, and it is not granted yet: CGEvents will be \
        dropped silently until it is.
        System Settings › Privacy & Security › Accessibility, then enable \(launchingAppName()) \
        (the app this host was launched from — Terminal, iTerm, or the Claude app's terminal — \
        not SillHost itself). Restart the host afterwards.
        """)
    }

    /// One line every 30 s while input is arriving and still going nowhere, so the phone tapping
    /// at a dead Mac is visible in the host's log instead of looking like a network problem.
    private func remindAboutAccessibilityIfNeeded() {
        guard !AXIsProcessTrusted() else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - Self.lastReminder > 30 else { return }
        Self.lastReminder = now
        print("Input is arriving but Accessibility is still off: enable \(Self.launchingAppName()) "
              + "in System Settings › Privacy & Security › Accessibility.")
    }

    /// The parent process, which is the app the permission actually attaches to. Launched by
    /// LaunchServices (Finder, `open`, a login item) the parent is launchd and the permission
    /// belongs to the app bundle itself: name it ("Sill") rather than "launchd".
    private static func launchingAppName() -> String {
        if getppid() == 1, let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
            return "\"\(name)\""
        }
        let fallback = "the app that launched this host"
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, ProcessInfo.processInfo.processIdentifier]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return fallback }
        let parent = info.kp_eproc.e_ppid
        var buffer = [CChar](repeating: 0, count: 1024)
        guard proc_name(parent, &buffer, UInt32(buffer.count)) > 0 else { return fallback }
        let name = String(cString: buffer)
        return name.isEmpty ? fallback : "\"\(name)\""
    }
}
