import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// Window-mode soft-keyboard Return after the unlock dialog, the terminal, and the focused
/// field have declined it. That branch used to mark the event `keyUnconfirmed`. `InputInjector.type`
/// is not on this path; these strokes are the same virtual key 36 (`kVK_Return`) down, then up.
/// Shift+Return is not included. That chord already has its own path.
package enum WindowReturnKey {
    package struct Stroke: Equatable, Sendable {
        package var virtualKey: UInt16
        package var down: Bool
    }

    /// Carbon `kVK_Return`.
    package static let virtualKey: UInt16 = 36

    package static func allowsPost(sharedPID: pid_t, controlOwned: Bool, frontmostPID: pid_t?,
                                   focusedAppPID: pid_t?, secureInput: Bool, visibleMenuCount: Int?) -> Bool {
        sharedPID > 0 && controlOwned && frontmostPID == sharedPID && focusedAppPID == sharedPID
            && !secureInput && visibleMenuCount == 0
    }

    package static func strokes(for event: InputEvent) -> [Stroke] {
        let count = plainReturnCount(in: event)
        guard count > 0 else { return [] }
        let pair = [Stroke(virtualKey: virtualKey, down: true), Stroke(virtualKey: virtualKey, down: false)]
        return Array(repeating: pair, count: count).flatMap { $0 }
    }

    /// HID Return (0x28) and keypad Enter (0x58) with no modifiers, or a text event whose every
    /// grapheme is a newline (`"\n"`, `"\r"`, `"\r\n"`). A key-up does not post a second pair.
    private static func plainReturnCount(in event: InputEvent) -> Int {
        switch event {
        case .key(let usage, true, let modifiers):
            guard modifiers == 0, usage == 0x28 || usage == 0x58 else { return 0 }
            return 1
        case .text(let text):
            let steps = TypedText.steps(for: text)
            guard !steps.isEmpty, steps.allSatisfy({ $0 == .returnKey }) else { return 0 }
            return steps.count
        default:
            return 0
        }
    }
}
