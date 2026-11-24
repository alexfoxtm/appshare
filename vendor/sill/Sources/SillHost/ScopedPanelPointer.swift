import CoreGraphics
import Foundation

/// Session-tap input for the verified window of a bundled agent or floating panel.
enum ScopedPanelPointer {
    enum Input {
        case click(CGMouseButton)
        case scroll(ScopedWheelScroll.PostedWheel)
    }

    static func scrollWheel(dx: Double, dy: Double, frame: CGRect,
                            remainder: inout CGPoint) -> ScopedWheelScroll.PostedWheel? {
        let limit = Double(Int32.max)
        let x = dx * min(frame.width, limit) + remainder.x
        let y = dy * min(frame.height, limit) + remainder.y
        let horizontal = min(max(x.rounded(.towardZero), -limit), limit)
        let vertical = min(max(y.rounded(.towardZero), -limit), limit)
        remainder = CGPoint(x: x - horizontal, y: y - vertical)
        guard horizontal != 0 || vertical != 0 else { return nil }
        var wheel = ScopedWheelScroll.PostedWheel.horizontal(Int32(horizontal))
        wheel.wheel1 = Int32(vertical)
        return wheel
    }

    static func canPlacePointer(localIdle: TimeInterval, snapshot: ScopedWheelScroll.Snapshot,
                                frame: CGRect) -> Bool {
        localIdle >= ScopedWheelScroll.localIdleRequired && snapshot.liveFrame == frame
            && !ScopedWheelScroll.popupMenuOpen(snapshot.windows)
    }

    static func withPointer(at anchor: CGPoint, in frame: CGRect, pointer: () -> CGPoint?,
                            buttonsDown: () -> Bool, canPost: (CGPoint) -> Bool,
                            warp: (CGPoint) -> Bool, post: (CGPoint) -> Bool) -> Bool {
        guard let home = pointer(), canPost(home), !buttonsDown(),
              let unchanged = pointer(), ScopedWheelScroll.near(unchanged, home, slop: ScopedWheelScroll.anchorSlop)
        else { return false }
        let moved = !ScopedWheelScroll.near(home, anchor, slop: ScopedWheelScroll.anchorSlop)
        if moved, !warp(anchor) { return false }
        let readback = pointer()
        let claimed = readback.flatMap { ScopedWheelScroll.claims($0, anchor: anchor, live: frame) ? $0 : nil }
        defer {
            if moved, let current = pointer(), !buttonsDown(),
               ScopedWheelScroll.near(current, claimed ?? anchor,
                                      slop: claimed == nil ? ScopedWheelScroll.strandSlop : ScopedWheelScroll.anchorSlop) {
                _ = warp(home)
            }
        }
        guard let claimed, !buttonsDown(), canPost(home), let current = pointer(),
              ScopedWheelScroll.near(current, claimed, slop: ScopedWheelScroll.anchorSlop) else { return false }
        return post(current)
    }

    @discardableResult
    static func post(_ input: Input, gate: ScopedPopupClick.Gate, eligible: Bool,
                     windowID: CGWindowID, at point: CGPoint, source: CGEventSource? = nil, stillAllowed: () -> Bool,
                     setWindowField: (CGEvent, CGEventField, Int64) -> Void = {
                         $0.setIntegerValueField($1, value: $2)
                     },
                     send: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }) -> Bool {
        guard eligible, ScopedPopupClick.panelRefusal(gate, eligible: eligible) == nil,
              windowID > 0, point.x.isFinite, point.y.isFinite, stillAllowed() else { return false }
        switch input {
        case .scroll(let wheel):
            return ScopedWheelPoster.post(wheel, at: point, windowID: windowID, source: source,
                                          setWindowField: setWindowField, send: send)
        case .click(let button):
            let right = button == .right
            guard let down = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                     mouseCursorPosition: point, mouseButton: button),
                  let up = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp,
                                   mouseCursorPosition: point, mouseButton: button) else { return false }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                setWindowField(event, .mouseEventWindowUnderMousePointer, Int64(windowID))
                setWindowField(event, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, Int64(windowID))
                send(event, .cgSessionEventTap)
            }
            return true
        }
    }
}
