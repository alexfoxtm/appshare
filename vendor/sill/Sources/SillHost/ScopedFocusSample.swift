import CoreGraphics
import Foundation
import StreamProtocol

/// The decision behind each `ScopedFocusedKeyboard` sample: after a tap or a focus change, which
/// kind 207 hint goes out, if any, and whether to sample again. The clock, the window check and every
/// Accessibility read come in through `IO`, so `Tests/checks/scoped-focus-sample` runs this code
/// with a fake clock and fake Accessibility answers. The observer owns one sampler for its lifetime.
final class ScopedFocusSampler<Element: Equatable, Window, Context, Budget> {
    struct Focus: Equatable {
        var state: ScopedFieldFocus.State = .none
        var editor: Element?
        var focused: Element?
        var window: Element?
    }

    struct IO {
        /// The host's monotonic clock in seconds (`ProcessInfo.systemUptime`).
        var now: () -> TimeInterval
        /// The verified window to read and the bounds its editor frame maps into, or nil.
        var target: () -> (Window, CGRect)?
        /// One Accessibility budget for this sample's editor reads, ending at the given time.
        var budget: (_ deadline: TimeInterval) -> Budget
        var readContext: (Window?, Budget) -> Context?
        var readFocus: (Context, Budget) -> Focus
        /// The element's Accessibility frame, read within the budget.
        var frame: (Element, Budget) -> CGRect?
        /// Whether the share is still current for a hint of this state: the Mirror observer's
        /// connection and control-scope check. A window share checks its own when it sends.
        var admits: (ScopedFieldFocus.State) -> Bool = { _ in true }
    }

    struct Outcome {
        /// The hint to send now.
        var publish: ScopedFieldFocus?
        /// Sample again shortly: a Mirror tap is still waiting for its editor.
        var resample: Bool
    }

    /// How long a Mirror tap waits for its editor.
    static var tapWindow: TimeInterval { 0.75 }
    /// How long one sample's editor reads may take together (`ScopedAXAccess`'s budget).
    static var readBudget: TimeInterval { 0.25 }

    let scope: String
    let requiresTapForFocus: Bool
    private(set) var tapPoint: CGPoint?
    private(set) var tapDeadline: TimeInterval?
    private(set) var focus = Focus()
    private(set) var hint: ScopedFieldFocus?

    init(scope: String, requiresTapForFocus: Bool) {
        self.scope = scope
        self.requiresTapForFocus = requiresTapForFocus
    }

    func tap(at point: CGPoint, now: TimeInterval) {
        tapPoint = point
        if requiresTapForFocus { tapDeadline = now + Self.tapWindow }
    }

    func sample(_ io: IO) -> Outcome {
        let next = decide(io)
        let resample = requiresTapForFocus && tapPoint != nil && tapDeadline.map { io.now() < $0 } == true
        return Outcome(publish: next, resample: resample)
    }

    private func decide(_ io: IO) -> ScopedFieldFocus? {
        let now = io.now()
        let awaitingTap = requiresTapForFocus && tapDeadline.map { now < $0 } == true
        let point = !requiresTapForFocus || awaitingTap ? tapPoint : nil
        // A Mirror tap's deadline bounds its whole lookup: nothing this sample finds goes out after it.
        let expiry = awaitingTap ? tapDeadline : nil
        if !awaitingTap {
            tapPoint = nil
            tapDeadline = nil
        }
        // Verify the window before the editor reads start their budget. The window check runs on budgets of
        // its own, and one that was slow but succeeded (260 ms) used to leave the editor no time, so the tap
        // sent `none` and no keyboard opened.
        let window = io.target()
        let verified = io.now()
        if let expiry, verified >= expiry { return nil }
        let access = io.budget(min(verified + Self.readBudget, expiry ?? .infinity))
        let current = io.readContext(window?.0, access).map { io.readFocus($0, access) } ?? Focus()
        let tappedEditor = point.flatMap { point in
            current.editor.flatMap { io.frame($0, access)?.contains(point) }
        } == true
        if requiresTapForFocus {
            if current.state == .text {
                // The focused editor may survive a toolbar click or change through Tab/Return.
                // Keep observing it without reopening a keyboard the person dismissed.
                guard tappedEditor else {
                    focus = current
                    return nil
                }
                tapPoint = nil
                tapDeadline = nil
            } else if current.state == .secure {
                tapPoint = nil
                tapDeadline = nil
            }
        }
        if hint != nil, current == focus {
            // A re-tap can reopen the keyboard without an AX focus-change notification.
            guard tappedEditor else { return nil }
        }
        var frame: ScopedFieldFocus.Frame?
        if current.state == .text, let editor = current.editor, let bounds = window?.1,
           let rect = io.frame(editor, access)?.intersection(bounds), !rect.isEmpty, bounds.width > 0, bounds.height > 0 {
            let x = (rect.minX - bounds.minX) / bounds.width
            let y = (rect.minY - bounds.minY) / bounds.height
            frame = .init(x: x, y: y, width: min(1 - x, rect.width / bounds.width),
                          height: min(1 - y, rect.height / bounds.height))
        }
        // Check again once the reads are done: a tap's answer never goes out past its deadline, nor after the
        // share or its control scope ended during the lookup.
        if let expiry, io.now() >= expiry { return nil }
        guard io.admits(current.state) else { return nil }
        focus = current
        let next = ScopedFieldFocus(scope: scope, seq: (hint?.seq ?? 0) + 1, state: current.state, frame: frame)
        hint = next
        return next
    }
}
