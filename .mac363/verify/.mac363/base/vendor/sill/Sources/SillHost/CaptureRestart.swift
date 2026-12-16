import Foundation

/// When macOS stops the ordinary capture by itself, the host starts again what streamed.
/// Adapted from Saffsanity/sill's `CaptureRestart` (#453 line: the retry schedule and the
/// no-answer cause).
///
/// Adaptations from upstream:
/// - The no-answer wait itself stays AppShare's `ScopedCaptureWait` (the 5 s start / 3 s stop
///   bounds): what is taken here is its meaning as a cause. A bounded call that never answered
///   (`ScopedCaptureWait.TimedOut`) classifies as `Cause.noAnswer` and is retried like an
///   interrupted capture-service connection.
/// - No `SILL_TEST_CAPTURE_STOP` script harness: no host in this tree takes it.
/// - No display polling (`watchesDisplays` / `displayLook`): the coordinator already learns of
///   display changes through `WindowCatalog.onDesktopDisplaysChanged`, which feeds
///   `displaysChanged`.
/// - `selectBegan(at:)` is the recount anchor: the coordinator calls it when a select for a
///   source begins, so a stream's run is measured from the select that started it. A select
///   that never starts still resets the count.
/// - User-facing words name AppShare, not Sill.
/// Pure: Foundation only.
struct CaptureRestart {
    // MARK: Why it stopped

    /// ScreenCaptureKit's error domain (SCStreamErrorDomain).
    static let streamErrorDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"

    /// Why a capture stopped, or a start failed.
    enum Cause: Equatable {
        /// −3821 (systemStoppedStream): macOS stopped it.
        case system
        /// −3805 (failedApplicationConnectionInterrupted), −3804 (…Invalid): the connection to
        /// the capture service.
        case interrupted
        /// −3815 (noCaptureSource), −3814 (noDisplayList), −3813 (noWindowList): what it
        /// captured is gone.
        case gone
        /// −3817 (userStopped): a person stopped it at the Mac (the menu bar's control for
        /// screen sharing).
        case person
        /// −3801 (userDeclined), −3803 (missingEntitlements): AppShare may not record the screen.
        case permission
        /// A bounded start, stop or look that did not answer in time
        /// (`ScopedCaptureWait.TimedOut`).
        case noAnswer
        /// Any other domain and code (a nil error from macOS reads as Foundation._GenericObjCError 0).
        case other(String, Int)
    }

    static func cause(domain: String, code: Int) -> Cause {
        guard domain == streamErrorDomain else { return .other(domain, code) }
        switch code {
        case -3821: return .system
        case -3805, -3804: return .interrupted
        case -3815, -3814, -3813: return .gone
        case -3817: return .person
        case -3801, -3803: return .permission
        default: return .other(domain, code)
        }
    }

    /// A stop error's cause, or a bounded call that never answered. `ScopedCaptureWait` is the
    /// AnswerWithin half of the upstream rule: its timeout already bounds every start, stop and
    /// update; here the timeout becomes a reason to try again.
    static func cause(error: Error) -> Cause {
        if error is ScopedCaptureWait.TimedOut { return .noAnswer }
        let ns = error as NSError
        return cause(domain: ns.domain, code: ns.code)
    }

    /// Whether a stop for this reason is started again.
    static func retried(_ cause: Cause) -> Bool {
        switch cause {
        case .person, .permission: return false
        case .system, .interrupted, .gone, .noAnswer, .other: return true
        }
    }

    /// The code's words in a line, "SCStreamErrorDomain -3821" (the domain's last part).
    static func codeWords(domain: String, code: Int) -> String? {
        let short = domain.split(separator: ".").last.map(String.init) ?? domain
        return short.isEmpty ? nil : "\(short) \(code)"
    }

    /// The cause in a line's words.
    static func words(_ cause: Cause) -> String {
        switch cause {
        case .system: return "macOS stopped it"
        case .interrupted: return "its connection to macOS's screen capture was interrupted"
        case .gone: return "what it captured is gone"
        case .person: return "stopped on this Mac, not by macOS"
        case .permission: return "AppShare may not record the screen"
        case .noAnswer: return "macOS's screen capture didn't answer"
        case .other: return "it stopped"
        }
    }

    /// "5 s", "0.25 s": a wait's words, whole seconds without a fraction, else to the hundredth.
    static func words(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s == s.rounded() { return "\(Int(s)) s" }
        return "\((s * 100).rounded() / 100) s"
    }

    // MARK: The state

    /// What to start again.
    enum Wanted: Equatable {
        case desktop
        case window(UInt32)
    }

    /// What the host is doing as an event comes.
    struct Context: Equatable {
        /// Devices connected.
        var devices: Int
        /// This Mac locked, or another user, the login window or nobody on its console.
        var locked: Bool
        /// The host is quitting.
        var quitting: Bool
    }

    enum Phase: Equatable {
        /// Nothing planned: a stream runs, or nothing is wanted.
        case idle
        /// A try is due, or under way.
        case trying
        /// The Desktop found no display: a change of the displays tries again.
        case waitingForDisplay
        /// The tries are spent: a pick, a new connection's included, or a change of the
        /// displays tries again.
        case gaveUp
        /// A person's stop, or a permission refused: nothing until a device picks.
        case stoppedHere(Cause)
    }

    /// What the host does after an event.
    struct Decision: Equatable {
        /// Select nothing now, as the host did at every stop before this rule: nothing streams,
        /// the devices are told.
        var deselect = false
        /// A try of `wanted`, this many seconds from now; nil: none due.
        var tryIn: TimeInterval?
        /// The line for the log; nil: none.
        var line: String?
    }

    /// The waits before the first try and each next one: six tries in about half a minute.
    static let delays: [TimeInterval] = [0.25, 1, 2, 4, 8, 15]
    static var maxTries: Int { delays.count }
    /// A stream whose select began this long before it stopped begins a new count.
    static let lasted: TimeInterval = 10

    private(set) var phase: Phase = .idle
    /// What is started again, and its words in a line ("the whole desktop", "window 42").
    private(set) var wanted: Wanted?
    private(set) var what = ""
    /// Tries made in this count.
    private(set) var tries = 0
    /// Why the last stop, or the last try, failed.
    private(set) var lastCause: Cause?
    /// The last try started its stream (which then stopped again within `lasted`).
    private(set) var lastTryStarted = false
    /// When this count's first stop came, and when the last select for a source began
    /// (`selectBegan`, an approximation of the stream's start).
    private(set) var countFrom: TimeInterval?
    private(set) var startedAt: TimeInterval?
    /// The plan's number, new at every event that plans or ends one: a try due from an older
    /// plan is not made (`due`).
    private(set) var plan = 0

    // MARK: Events

    /// A select for a source began (a pick, a retry, a reapply): the next stop measures its run
    /// from here.
    mutating func selectBegan(at now: TimeInterval) {
        startedAt = now
    }

    /// A capture that had started stopped by itself (`cause`, its code's words `code`), while
    /// `wanted` streamed (nil: nothing the rule starts again: the placeholder, nothing at all).
    mutating func stopped(_ cause: Cause, code: String?, wanted: Wanted?, what: String, context: Context,
                          at now: TimeInterval) -> Decision {
        let ran = startedAt.map { max(0, now - $0) }
        startedAt = nil
        plan += 1
        // A stream that ran long enough, or none seen to start: a new count.
        if ran.map({ $0 >= Self.lasted }) ?? true {
            tries = 0
            countFrom = now
            lastTryStarted = false
        }
        if countFrom == nil { countFrom = now }
        lastCause = cause
        self.wanted = wanted
        self.what = what
        guard wanted != nil, !context.quitting else { phase = .idle; return Decision(deselect: !context.quitting) }
        guard context.devices > 0 else { phase = .idle; return Decision(deselect: true) }
        guard !context.locked else { phase = .idle; return Decision(deselect: true, line: Self.lockedLine) }
        guard Self.retried(cause) else {
            phase = .stoppedHere(cause)
            return Decision(deselect: true, line: Self.notRetriedLine(cause, code: code))
        }
        guard tries < Self.maxTries else { return giveUp(at: now, deselect: true) }
        phase = .trying
        let delay = Self.delays[tries]
        return Decision(deselect: !Self.restartsInPlace(cause), tryIn: delay,
                        line: "Capture: \(Self.words(cause))\(Self.inParens(code)); starting \(what) again in "
                        + "\(Self.words(delay)) (try \(tries + 1) of \(Self.maxTries)).")
    }

    /// Whether the try after a stop for this reason restarts the source in place: `active`
    /// still names it, so the devices keep their last picture for that moment, as at any
    /// restart. Not when the connection to the capture service was interrupted or did not
    /// answer: its next start can take seconds, so nothing is selected first and the devices
    /// are told at once that nothing streams.
    static func restartsInPlace(_ cause: Cause) -> Bool {
        switch cause {
        case .interrupted, .noAnswer: return false
        default: return true
        }
    }

    /// A try's time came, for the plan it was made for: whether to make it now (its number),
    /// and what to do otherwise.
    mutating func due(plan p: Int, context: Context, at now: TimeInterval) -> (tryNumber: Int?, decision: Decision) {
        guard p == plan, phase == .trying, wanted != nil else { return (nil, Decision()) }
        if context.quitting { end(); return (nil, Decision()) }
        if context.devices == 0 { end(); return (nil, Decision()) }
        if context.locked { end(); return (nil, Decision(line: Self.lockedLine)) }    // the lock's placeholder, if up, stays
        tries += 1
        return (tries, Decision())
    }

    /// Just before a try's select, after its looks: nil when it goes on; else the plan ends as
    /// `due` would end it, or has ended already (a pick or a start meanwhile: nothing more to do).
    mutating func recheck(plan p: Int, context: Context) -> Decision? {
        guard p == plan, phase == .trying else { return Decision() }
        if context.quitting || context.devices == 0 { end(); return Decision() }
        if context.locked { end(); return Decision(line: Self.lockedLine) }
        return nil
    }

    /// How a try went.
    enum Outcome: Equatable {
        /// Its stream started.
        case started
        /// It did not start: why, and the code's words.
        case failed(Cause, code: String?)
        /// The window is gone from a fresh look.
        case gone
        /// The Desktop: no display is on.
        case noDisplay
    }

    /// The outcome of the try `due` let the host make (nothing when that plan has ended meanwhile).
    mutating func tried(_ outcome: Outcome, context: Context, at now: TimeInterval) -> Decision {
        guard phase == .trying else { return Decision() }
        switch outcome {
        case .started:
            return started(at: now)
        case .failed(let cause, let code):
            lastCause = cause
            lastTryStarted = false
            plan += 1
            guard Self.retried(cause) else {
                phase = .stoppedHere(cause)
                return Decision(deselect: true, line: Self.notRetriedLine(cause, code: code))
            }
            guard tries < Self.maxTries else { return giveUp(at: now, deselect: true) }
            let delay = Self.delays[tries]
            return Decision(tryIn: delay, line: "Capture: \(what) didn't start again (\(Self.words(cause))\(Self.inParens(code, joined: ", ")));"
                            + " trying again in \(Self.words(delay)) (try \(tries + 1) of \(Self.maxTries)).")
        case .gone:
            let line = "Capture: \(what) is gone; nothing to start again."
            end()
            return Decision(deselect: true, line: line)
        case .noDisplay:
            phase = .waitingForDisplay
            plan += 1
            return Decision(deselect: true, line: "Capture: no display is on; \(what) starts again when one is.")
        }
    }

    /// A capture's stream started: the rule's own try, a device's pick, anything. Ends the plan;
    /// after tries, says so.
    mutating func started(at now: TimeInterval) -> Decision {
        startedAt = now
        let was = phase
        phase = .idle
        plan += 1
        switch was {
        case .trying:
            lastTryStarted = true
            let since = countFrom.map { Self.words(Self.tenths(max(0, now - $0))) } ?? "0 s"
            return Decision(line: "Capture: \(what) streams again, \(since) after the capture stopped (try \(tries) of \(Self.maxTries)).")
        case .waitingForDisplay, .gaveUp:
            return Decision(line: "Capture: \(what) streams again.")
        case .idle, .stoppedHere:
            return Decision()
        }
    }

    /// A device picked `source` (nil: nothing). Another source than the plan's ends the plan
    /// (the person chose, and their pick is served as always); the same one is served as a
    /// pick, and its start ends the plan anyway. Any pick ends a person's stop's wait.
    mutating func picked(_ source: Wanted?) {
        switch phase {
        case .idle: return
        case .stoppedHere: end()
        case .trying, .waitingForDisplay, .gaveUp: if source != wanted { end() }
        }
    }

    /// The displays changed while the rule waits for a display or has given up: one more try,
    /// at once. The coordinator feeds this from `WindowCatalog.onDesktopDisplaysChanged`.
    mutating func displaysChanged(context: Context, at now: TimeInterval) -> Decision {
        guard wanted != nil, phase == .waitingForDisplay || phase == .gaveUp else { return Decision() }
        guard context.devices > 0, !context.locked, !context.quitting else { return Decision() }
        plan += 1
        phase = .trying
        tries = min(tries, Self.maxTries - 1)
        return Decision(tryIn: 0, line: "Capture: the displays changed; trying \(what) again.")
    }

    private mutating func end() {
        phase = .idle
        wanted = nil
        plan += 1
    }

    private mutating func giveUp(at now: TimeInterval, deselect: Bool) -> Decision {
        phase = .gaveUp
        plan += 1
        let spent = countFrom.map { Self.words(Self.tenths(max(0, now - $0))) } ?? "0 s"
        let head = "Capture: gave up on \(what) after \(tries) tries in \(spent)"
        switch gaveUpReason {
        case .noAnswer:
            return Decision(deselect: deselect, line: head + ": macOS's screen capture isn't answering. Quit and reopen AppShare to stream again.")
        case .keepsStopping:
            return Decision(deselect: deselect, line: head + ": macOS keeps stopping it. A pick on a device tries again.")
        case .other:
            return Decision(deselect: deselect, line: head + " (\(lastCause.map(Self.words) ?? "it stopped")). A pick on a device tries again.")
        }
    }

    private enum GaveUpReason { case noAnswer, keepsStopping, other }

    /// Why the rule gave up, as its words say it: a capture service that does not answer (only
    /// a new process is certain to cure it), a capture that keeps stopping, or anything else.
    private var gaveUpReason: GaveUpReason {
        switch lastCause {
        case .noAnswer?, .interrupted?: return .noAnswer
        default: return lastTryStarted ? .keepsStopping : .other
        }
    }

    // MARK: Words

    /// The menu's words while a retry is pending; nil when nothing is owed. Not wired to the
    /// menu in this tree: the ordinary path has no capture-state notice channel (the scoped
    /// path's `liveScopedWindowNote` is scoped-only), so the coordinator prints the log lines and
    /// a follow-up wires this when the menu grows one.
    var note: String? {
        switch phase {
        case .idle:
            return nil
        case .trying:
            switch lastCause {
            case .interrupted?, .noAnswer?: return "macOS's screen capture was interrupted. Starting it again…"
            default: return "macOS stopped the capture. Starting it again…"
            }
        case .waitingForDisplay:
            return "No display is on. The desktop streams again when one is."
        case .gaveUp:
            switch gaveUpReason {
            case .noAnswer: return "macOS's screen capture isn't answering. Quit and reopen AppShare to stream again."
            case .keepsStopping: return "macOS keeps stopping the capture. Pick a window on the device to try again."
            case .other: return "The capture couldn't start again. Pick a window on the device to try again."
            }
        case .stoppedHere(let cause):
            return cause == .person
                ? "Screen sharing was stopped on this Mac. Pick a window on the device to stream again."
                : "AppShare can't record the screen. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording."
        }
    }

    static let lockedLine = "Capture: not starting it again: this Mac is locked or another user is on its screen, and the lock decides what streams."

    static func notRetriedLine(_ cause: Cause, code: String?) -> String {
        switch cause {
        case .person:
            return "Capture: \(words(cause))\(inParens(code)); AppShare won't start it again until a device picks something."
        default:
            return "Capture: \(words(cause))\(inParens(code)); AppShare won't start it again until it may."
        }
    }

    /// " (SCStreamErrorDomain -3821)", or with `joined` before it inside parentheses already
    /// open; "" for none.
    static func inParens(_ code: String?, joined: String? = nil) -> String {
        guard let code, !code.isEmpty else { return "" }
        if let joined { return joined + code }
        return " (\(code))"
    }

    /// Seconds to the tenth, for a line.
    static func tenths(_ s: TimeInterval) -> TimeInterval { (s * 10).rounded() / 10 }
}
