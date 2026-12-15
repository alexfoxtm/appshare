import CoreGraphics
import Foundation

/// Builds a pixel wheel with the verified point, window and gesture fields.
enum ScopedWheelPoster {
    /// The window and its live hit have already been verified by the caller.
    static func post(_ wheel: ScopedWheelScroll.PostedWheel, at point: CGPoint, windowID: CGWindowID,
                     pid: pid_t, source: CGEventSource) -> Bool {
        guard pid > 0 else { return false }
        return post(wheel, at: point, windowID: windowID, source: source, send: { event, _ in
            event.postToPid(pid)
        })
    }

    /// Cursor placement for the legacy wheel fixture.
    @discardableResult
    static func warp(to point: CGPoint, source: CGEventSource?) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        source?.localEventsSuppressionInterval = ScopedWheelScroll.warpSuppression
        let warped = CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
        source?.localEventsSuppressionInterval = ScopedWheelScroll.warpSuppression
        return warped == .success
    }

    /// On macOS 27, posting at the session tap left the HID wheel count and age unchanged.
    /// The local-input gate uses the HID scroll age to detect Mac wheels between scoped posts.
    @discardableResult
    static func post(_ wheel: ScopedWheelScroll.PostedWheel, at point: CGPoint, windowID: CGWindowID,
                     source: CGEventSource?,
                     setWindowField: (CGEvent, CGEventField, Int64) -> Void = {
                         $0.setIntegerValueField($1, value: $2)
                     },
                     send: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }) -> Bool {
        guard point.x.isFinite, point.y.isFinite, windowID > 0 else { return false }
        guard let event = makeWheel(wheel, at: point, windowID: windowID, source: source,
                                    setWindowField: setWindowField) else { return false }
        send(event, .cgSessionEventTap)
        return true
    }

    private static func makeWheel(_ wheel: ScopedWheelScroll.PostedWheel, at point: CGPoint, windowID: CGWindowID,
                                  source: CGEventSource?,
                                  setWindowField: (CGEvent, CGEventField, Int64) -> Void) -> CGEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: wheel.wheel1, wheel2: wheel.wheel2, wheel3: 0) else { return nil }
        event.location = point
        event.flags = CGEventFlags(rawValue: wheel.flagsRaw)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: wheel.continuous)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(wheel.wheel1))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(wheel.wheel2))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: wheel.scrollPhase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: wheel.momentumPhase)
        setWindowField(event, .mouseEventWindowUnderMousePointer, Int64(windowID))
        setWindowField(event, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent, Int64(windowID))
        return event
    }
}
