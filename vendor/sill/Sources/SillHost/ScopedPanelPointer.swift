import CoreGraphics

/// Session-tap input for the verified window of a bundled agent or floating panel.
enum ScopedPanelPointer {
    enum Input {
        case click(CGMouseButton)
        case scroll(ScopedWheelScroll.PostedWheel)
    }

    @discardableResult
    static func post(_ input: Input, gate: ScopedPopupClick.Gate, eligible: Bool,
                     windowID: CGWindowID, at point: CGPoint, stillAllowed: () -> Bool,
                     setWindowField: (CGEvent, CGEventField, Int64) -> Void = {
                         $0.setIntegerValueField($1, value: $2)
                     },
                     send: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }) -> Bool {
        guard ScopedPopupClick.panelRefusal(gate, eligible: eligible) == nil,
              windowID > 0, point.x.isFinite, point.y.isFinite, stillAllowed() else { return false }
        switch input {
        case .scroll(let wheel):
            return ScopedWheelPoster.post(wheel, at: point, windowID: windowID, source: nil,
                                          setWindowField: setWindowField, send: send)
        case .click(let button):
            let right = button == .right
            guard let down = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                     mouseCursorPosition: point, mouseButton: button),
                  let up = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp,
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
