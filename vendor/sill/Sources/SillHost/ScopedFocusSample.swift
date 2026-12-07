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
        /// The deadline of the Mirror tap this hint answers, on `IO.now`'s clock, or nil when no tap waits for
        /// it. The send point checks it again (`ScopedTapDeadline`).
        var deadline: TimeInterval?
        /// Sample again shortly: a Mirror tap is still waiting for its editor. Pass `retry: true` to that sample.
        var resample: Bool
    }

    /// How long a Mirror tap waits for its editor.
    static var tapWindow: TimeInterval { ScopedTapDeadline.window }
    /// How long one sample's editor reads may take together (`ScopedAXAccess`'s budget).
    static var readBudget: TimeInterval { 0.25 }

    let scope: String
    let requiresTapForFocus: Bool
    private(set) var tapPoint: CGPoint?
    private(set) var tapDeadline: TimeInterval?
    /// The Mirror viewer's token from the release at `tapPoint` (`ScopedFieldTap`), echoed only by the text hint
    /// that release finds in an editor. Each tap replaces it, and it ends with its tap.
    private(set) var tapToken: String?
    /// False when this release was refused or did not identify the editor. The point is then not a reason
    /// to publish another text hint for the editor that already has focus.
    private var tapIdentifiesEditor = false
    /// The editor this tap named. An unchanged focus is republished only when the sampled editor is this
    /// element. A point that also lies in a different editor does not reopen that editor.
    private var tappedElement: Element?
    private(set) var focus = Focus()
    /// The focus a published sequence is bound to. Duplicate suppression may advance `focus`
    /// without publishing another sequence. Key input stays on this focus.
    private(set) var publishedFocus = Focus()
    private(set) var hint: ScopedFieldFocus?
    /// The send point dropped `hint` (`withdraw`), so the viewer still holds the state before it. The next sample
    /// then sends what it finds even when that matches `focus`.
    private var withdrawn = false

    init(scope: String, requiresTapForFocus: Bool) {
        self.scope = scope
        self.requiresTapForFocus = requiresTapForFocus
    }

    func tap(at point: CGPoint, now: TimeInterval, fieldTap: String? = nil, identifiesEditor: Bool = true,
             element: Element? = nil) {
        tapIdentifiesEditor = identifiesEditor
        guard identifiesEditor else {
            tapPoint = nil
            tapToken = nil
            tapDeadline = nil
            tappedElement = nil
            return
        }
        tapPoint = point
        tappedElement = element
        tapToken = requiresTapForFocus ? fieldTap : nil
        if requiresTapForFocus { tapDeadline = ScopedTapDeadline.forTap(at: now) }
    }

    /// Whether `live` is the focus the current sequence was published for. The focused child can
    /// change inside that editor without a new sequence. A different editor is not this sequence's
    /// target, even when duplicate suppression has already recorded it.
    func bindsInput(_ live: Focus) -> Bool {
        live.state == publishedFocus.state && live.editor == publishedFocus.editor
            && live.window == publishedFocus.window
    }

    /// The send point dropped the hint with this `seq` because its tap had expired (`ScopedTapDeadline.admits`).
    /// If it is still the latest hint, it counts as never sent, and this returns true: the observer must sample
    /// again (`ScopedSampleSchedule.reconcile`). The report reaches the main actor after the drop, so a sample may
    /// already have found the same state and skipped it as sent, and a still field sends no notification. A later
    /// hint has replaced it otherwise, nothing changes, and this returns false.
    @discardableResult
    func withdraw(_ seq: Int64) -> Bool {
        guard hint?.seq == seq else { return false }
        withdrawn = true
        return true
    }

    /// `retry`: this sample is only the retry an earlier one asked for (`Outcome.resample`), with no tap or
    /// focus notification since.
    func sample(_ io: IO, retry: Bool = false) -> Outcome {
        let next = decide(io, retry: retry)
        let resample = requiresTapForFocus && tapPoint != nil && tapDeadline.map { io.now() < $0 } == true
        return Outcome(publish: next?.hint, deadline: next?.deadline, resample: resample)
    }

    private func decide(_ io: IO, retry: Bool) -> (hint: ScopedFieldFocus, deadline: TimeInterval?)? {
        let now = io.now()
        let awaitingTap = requiresTapForFocus && tapDeadline.map { now < $0 } == true
        let point = !requiresTapForFocus || awaitingTap ? tapPoint : nil
        let named = tappedElement
        // A Mirror tap's deadline bounds its whole lookup: nothing this sample finds goes out after it.
        let expiry = awaitingTap ? tapDeadline : nil
        if !awaitingTap {
            tapPoint = nil
            tapDeadline = nil
            tapToken = nil
            tappedElement = nil
        }
        // A retry only serves its tap. Once the tap has expired it reads nothing and sends nothing; a focus
        // notification in the meantime replaces the retry with a sample of its own.
        if retry, expiry == nil { return nil }
        let window: (Window, CGRect)?
        let access: Budget
        if requiresTapForFocus {
            // A Mirror sample verifies its window before the editor reads start their budget. The window check
            // runs on budgets of its own and can be slow but succeed (260 ms). Counted in, it left the reads no
            // time: a tap sent `none` and opened no keyboard, and a focus notification while the person typed
            // sent `none` and closed the keyboard the tap had opened. A pending tap's deadline still bounds it all.
            window = io.target()
            let verified = io.now()
            guard ScopedTapDeadline.allows(expiry, at: verified) else { return nil }
            access = io.budget(min(verified + Self.readBudget, expiry ?? .infinity))
        } else {
            // A window share keeps the budget it always had, from the sample's start, window check included.
            access = io.budget(io.now() + Self.readBudget)
            window = io.target()
        }
        let current = io.readContext(window?.0, access).map { io.readFocus($0, access) } ?? Focus()
        let pointInEditor = point.flatMap { point in
            current.editor.flatMap { io.frame($0, access)?.contains(point) }
        } == true
        // No named element keeps the point check. A named element has to be the editor this sample read.
        let sameElement = named.map { current.editor == $0 } ?? true
        let tappedEditor = tapIdentifiesEditor && pointInEditor && sameElement
        // The release this text hint answers: only the one whose point is in the editor.
        var answered: String?
        if requiresTapForFocus {
            if current.state == .text {
                // The focused editor may survive a toolbar click or change through Tab/Return.
                // Keep observing it without reopening a keyboard the person dismissed.
                guard tappedEditor else {
                    focus = current
                    return nil
                }
                answered = tapToken
                tapPoint = nil
                tapDeadline = nil
                tapToken = nil
            } else if current.state == .secure {
                tapPoint = nil
                tapDeadline = nil
                tapToken = nil
            }
        }
        if let named, current.state == .text, current.editor != named {
            // The tap named a different editor from the one this sample read. A's focused child can
            // change without the records matching, and that mismatch is not a reason to publish A.
            // The new child is recorded so the next sample of the same child does not publish it either.
            // Once the named editor is the one this sample reads, it may still open the keyboard.
            focus = current
            withdrawn = false
            return nil
        }
        if hint != nil, current == focus, !withdrawn {
            // A re-tap can reopen the keyboard without an AX focus-change notification.
            // The sampled editor has to be the element the tap named. Overlap with another field is not enough.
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
        // Check again once the reads and the admission check are done: a tap's answer never goes out past its
        // deadline, nor after the share or its control scope ended during the lookup.
        guard io.admits(current.state) else { return nil }
        guard ScopedTapDeadline.allows(expiry, at: io.now()) else { return nil }
        focus = current
        publishedFocus = current
        let next = ScopedFieldFocus(scope: scope, seq: (hint?.seq ?? 0) + 1, state: current.state, frame: frame,
                                    fieldTap: answered)
        hint = next
        withdrawn = false
        return (next, expiry)
    }
}

/// A Mirror tap's deadline on the host's uptime clock (`ProcessInfo.systemUptime`, the sampler's `IO.now`).
/// The sampler checks it after its reads and the admission check, and `StreamServer.sendScoped` checks it once
/// more at its send point on the network queue, so a tap's hint never goes out after the tap expired.
enum ScopedTapDeadline {
    /// How long a Mirror tap waits for its answer.
    static var window: TimeInterval { 0.75 }

    /// The deadline of a Mirror tap the host handles at `now`: the observer's sampler gives each tap this one
    /// (`ScopedFocusSampler.tap`), and so does the `none` that goes out at once for a tap released over no
    /// admitted window (`StreamCoordinator.refreshMirrorFieldFocus`).
    static func forTap(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        now + window
    }

    /// Whether a hint bound to `deadline` may still go out at `now`. nil: no tap waits for the hint.
    static func allows(_ deadline: TimeInterval?, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        deadline.map { now < $0 } ?? true
    }

    /// The send point's decision (`StreamServer.sendScoped`, on the network queue): whether the hint goes out now.
    /// When its tap has expired, `dropped` runs, so the observer that made the hint counts it as never sent
    /// (`ScopedFocusSampler.withdraw`) and samples again to send the state the viewer missed.
    static func admits(_ deadline: TimeInterval?, at now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                       dropped: (() -> Void)?) -> Bool {
        if allows(deadline, at: now) { return true }
        dropped?()
        return false
    }
}

/// Schedules a tap's read and the ordinary focus check after Accessibility has settled.
/// They use a single timer. A focus notification may arrive just before a tap retry is due.
struct ScopedSampleSchedule {
    static let delay: TimeInterval = 0.1
    private var focusCheckAt: TimeInterval?
    private var tapRetryAt: TimeInterval?
    /// A read already due before the tap expires. An immediate notification sample reads now,
    /// and this due time still runs if that sample finds no usable frame.
    private var carriedReadAt: TimeInterval?

    /// A sample is waiting.
    private(set) var waiting = false
    /// The waiting sample is only the retry the last sample asked for (`Outcome.resample`).
    private(set) var retry = false

    /// A new tap replaces both waits. During a pending tap, a focus notification gets its
    /// own settled read. If the next tap retry would miss expiry, sample the notification now
    /// without dropping a read already due before that expiry.
    mutating func notify(pendingTapDeadline: TimeInterval? = nil,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        if let deadline = pendingTapDeadline {
            let settled = now + Self.delay
            if let previous = focusCheckAt, previous > now, previous < deadline, previous < settled {
                carriedReadAt = min(carriedReadAt ?? previous, previous)
            }
            if let carried = carriedReadAt, carried <= now || carried >= deadline {
                carriedReadAt = nil
            }
            focusCheckAt = settled
            let needsTimer = reconcile()
            if let tapRetryAt, now < deadline, tapRetryAt >= deadline {
                // The immediate sample takes the place of the retry that would miss expiry.
                // carriedReadAt keeps a separate read that is still due before expiry.
                self.tapRetryAt = now
                return 0
            }
            return needsTimer ? Self.delay : nil
        }
        focusCheckAt = nil
        tapRetryAt = nil
        carriedReadAt = nil
        waiting = true
        retry = false
        return Self.delay
    }

    /// The sample that just ran asked for a retry. True: start the wait.
    mutating func resample() -> Bool {
        guard !waiting else { return false }
        waiting = true
        retry = true
        return true
    }

    /// The sampler withdrew a hint the send point dropped (`ScopedFocusSampler.withdraw`): the next ordinary
    /// sample sends what it finds. A waiting sample keeps its time and becomes ordinary if it was a retry. True
    /// only when nothing waits: start the wait.
    mutating func reconcile() -> Bool {
        retry = false
        guard !waiting else { return false }
        waiting = true
        return true
    }

    /// Preserve the notification's own settled read when a tap sampled earlier. If verification
    /// crossed the tap deadline, re-read current focus without that expired tap. A read that was
    /// already due before expiry still runs when an immediate sample found no usable frame.
    mutating func nextDelay(started: TimeInterval, finished: TimeInterval, tapDeadline: TimeInterval?,
                            needsRetry: Bool) -> TimeInterval? {
        if let carried = carriedReadAt,
           started >= carried || !needsRetry || tapDeadline.map({ finished >= $0 }) == true {
            carriedReadAt = nil
        }
        if !needsRetry {
            tapRetryAt = nil
        } else if started >= (tapRetryAt ?? started) {
            // A settled focus read between tap retries does not move the next retry.
            let readTime = finished - started
            let next = max(finished, (tapRetryAt ?? started) + Self.delay + readTime)
            tapRetryAt = next
            if let tapDeadline, next >= tapDeadline {
                // Leave enough time for one more verification, including a 25 ms AX message.
                let lastStart = tapDeadline - max(0.025, readTime)
                if finished < lastStart { tapRetryAt = lastStart }
            }
        }
        var scheduled: TimeInterval?
        if let focusCheckAt {
            let crossedDeadline = tapDeadline.map { started < $0 && $0 <= finished } ?? false
            if started < focusCheckAt || crossedDeadline {
                _ = reconcile()
                scheduled = max(0, min(tapRetryAt ?? focusCheckAt, focusCheckAt) - finished)
            } else {
                self.focusCheckAt = nil
            }
        }
        if scheduled == nil, let tapRetryAt, resample() {
            scheduled = max(0, tapRetryAt - finished)
        }
        if let carried = carriedReadAt, needsRetry, let deadline = tapDeadline,
           finished < deadline, carried < deadline {
            let carriedDelay = max(0, carried - finished)
            if scheduled == nil || carriedDelay < scheduled! {
                _ = reconcile()
                return carriedDelay
            }
        }
        return scheduled
    }

    /// The wait ended and the sample runs now. Returns whether it is only a retry (`ScopedFocusSampler.sample`).
    mutating func fire() -> Bool {
        defer { retry = false }
        waiting = false
        return retry
    }
}

/// The window element a Mirror observer reads (`StreamCoordinator.refreshMirrorFieldFocus`), proved once and kept
/// across samples. Each sample validates the kept element once; an element that no longer validates is proved
/// again, and a new proof counts only once it validates too.
struct ScopedProvedWindow<Element> {
    private(set) var element: Element?

    mutating func current(prove: () -> Element?, valid: (Element) -> Bool) -> Element? {
        if let element, valid(element) { return element }
        element = prove().flatMap { valid($0) ? $0 : nil }
        return element
    }
}
