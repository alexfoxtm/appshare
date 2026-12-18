import Foundation

struct StartFailure: Error {}

final class FailingStream: ScopedCaptureStream, @unchecked Sendable {
    private let lock = NSLock()
    private var stops = 0
    var stopCount: Int { lock.withLock { stops } }

    func startCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        completionHandler?(StartFailure())
    }

    func stopCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        lock.withLock { stops += 1 }
        completionHandler?(nil)
    }
}

final class FakeStream: ScopedCaptureStream, @unchecked Sendable {
    private typealias Completion = @Sendable (Error?) -> Void
    private let lock = NSLock()
    private let startRelease = DispatchSemaphore(value: 0)
    private let delayed: Bool
    private var start: Completion?
    private var stop: Completion?
    private var retirements = 0
    private var stops = 0

    init(delayed: Bool = false) { self.delayed = delayed }

    var retirementCount: Int { lock.withLock { retirements } }
    var stopCount: Int { lock.withLock { stops } }
    var stopPending: Bool { lock.withLock { stop != nil } }

    func startCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        guard delayed else {
            completionHandler?(nil)
            completionHandler?(nil)
            return
        }
        lock.withLock { start = completionHandler }
        startRelease.wait()
    }

    func stopCapture(completionHandler: (@Sendable (Error?) -> Void)?) {
        lock.withLock { stops += 1 }
        guard let completionHandler else {
            lock.withLock { retirements += 1 }
            return
        }
        if delayed { lock.withLock { stop = completionHandler } }
        else { completionHandler(nil) }
    }

    func finishStart() {
        let completion = lock.withLock { start }
        precondition(completion != nil)
        completion?(nil)
        completion?(nil)
        startRelease.signal()
    }

    func finishStop() {
        let completion = lock.withLock { stop }
        precondition(completion != nil)
        completion?(nil)
        completion?(nil)
    }
}

let clock = ContinuousClock()
var recovery = ScopedCaptureRecovery()
var pauses = [TimeInterval]()
while let delay = recovery.nextDelay(current: true) { pauses.append(delay) }
precondition(pauses == [0.25, 0.5, 1] && recovery.nextDelay(current: true) == nil)
let captureDomain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"
precondition(ScopedCaptureRecovery.wakesFirst(displayAsleep: true, noDisplay: false, wakeAllowed: true))
precondition(ScopedCaptureRecovery.wakesFirst(displayAsleep: false, noDisplay: true, wakeAllowed: true))
precondition(!ScopedCaptureRecovery.wakesFirst(displayAsleep: true, noDisplay: true, wakeAllowed: false))
precondition(!ScopedCaptureRecovery.wakesFirst(displayAsleep: false, noDisplay: false, wakeAllowed: true))
for code in [-3802, -3804, -3805, -3811, -3821] {
    precondition(ScopedCaptureRecovery.permits(errorDomain: captureDomain, code: code))
}
precondition(!ScopedCaptureRecovery.permits(errorDomain: captureDomain, code: -3803) &&
             !ScopedCaptureRecovery.permits(errorDomain: captureDomain, code: -3801) &&
             !ScopedCaptureRecovery.permits(errorDomain: captureDomain, code: -3817) &&
             !ScopedCaptureRecovery.permits(errorDomain: "Other", code: -3821))
var nonFinite = ScopedCaptureRecovery()
precondition(nonFinite.nextDelay(current: true, now: .nan) == nil
    && nonFinite.nextDelay(current: true, now: .infinity) == nil)
var cancelledRecovery = ScopedCaptureRecovery()
precondition(cancelledRecovery.nextDelay(current: true) == 0.25)
precondition(cancelledRecovery.nextDelay(current: false) == nil)
var flapping = ScopedCaptureRecovery()
for attempt in 0..<3 {
    precondition(flapping.nextDelay(current: true, now: Double(attempt) * 2) != nil)
    flapping.recovered(now: Double(attempt) * 2 + 1)
}
precondition(flapping.nextDelay(current: true, now: 6) == nil)
flapping.recovered(now: 7)
precondition(flapping.nextDelay(current: true, now: 7 + ScopedCaptureRecovery.stableDuration) == 0.25)
let failing = FailingStream()
do {
    try await failing.startBoundedCapture(until: clock.now + .seconds(1))
    preconditionFailure("A failed start succeeded")
} catch is StartFailure {}
precondition(failing.stopCount == 0)
for scoped in [true, false] {
    let active = FakeStream()
    try await active.startBoundedCapture(until: scoped ? clock.now + .seconds(1) : nil)
    await active.stopBoundedCapture(until: scoped ? clock.now + .seconds(1) : nil)
    precondition(active.stopCount == 1 && active.retirementCount == 0)

    // The start call blocks and the stop does not complete before its deadline.
    let old = FakeStream(delayed: true)
    let began = clock.now
    do {
        try await old.startBoundedCapture(until: scoped ? began + .milliseconds(120) : nil)
        preconditionFailure("A hung start succeeded")
    } catch {}
    let startElapsed = began.duration(to: clock.now)
    precondition(scoped ? startElapsed < .seconds(1) : startElapsed >= .seconds(5) && startElapsed < .seconds(7))

    let stopBegan = clock.now
    await old.stopBoundedCapture(until: scoped ? stopBegan + .milliseconds(120) : nil)
    let stopElapsed = stopBegan.duration(to: clock.now)
    precondition(scoped ? stopElapsed < .seconds(1) : stopElapsed >= .seconds(3) && stopElapsed < .seconds(5))
    precondition(old.stopPending && old.retirementCount == 1)

    let successor = FakeStream()
    try await successor.startBoundedCapture(until: scoped ? clock.now + .seconds(1) : nil)
    old.finishStart()
    old.finishStop()
    let retirementDeadline = clock.now + .seconds(1)
    while old.retirementCount < 2 && clock.now < retirementDeadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    precondition(old.retirementCount == 2 && old.stopCount == 3 && successor.stopCount == 0)
    print("\(scoped ? "Scoped" : "Ordinary") capture: normal return, hung start and stop, and fenced late completions passed.")
}

// MARK: CaptureRestart (ordinary capture, #453 line)

// A stop error's cause, including a bounded call that never answered.
let ordinaryDomain = CaptureRestart.streamErrorDomain
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3821) == .system)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3805) == .interrupted)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3804) == .interrupted)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3815) == .gone)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3814) == .gone)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3813) == .gone)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3817) == .person)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3801) == .permission)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -3803) == .permission)
precondition(CaptureRestart.cause(domain: ordinaryDomain, code: -9999) == .other(ordinaryDomain, -9999))
precondition(CaptureRestart.cause(domain: "Other", code: 0) == .other("Other", 0))
precondition(CaptureRestart.cause(domain: "Other", code: -3821) == .other("Other", -3821))
// The AnswerWithin half: a bounded call that never answered is a reason to try again.
precondition(CaptureRestart.cause(error: ScopedCaptureWait.TimedOut()) == .noAnswer)
precondition(CaptureRestart.cause(error: NSError(domain: ordinaryDomain, code: -3821, userInfo: nil)) == .system)
for cause in [CaptureRestart.Cause.system, .interrupted, .gone, .noAnswer, .other("x", 1)] as [CaptureRestart.Cause] {
    precondition(CaptureRestart.retried(cause))
}
precondition(!CaptureRestart.retried(.person) && !CaptureRestart.retried(.permission))
precondition(CaptureRestart.restartsInPlace(.system) && CaptureRestart.restartsInPlace(.gone)
    && !CaptureRestart.restartsInPlace(.interrupted) && !CaptureRestart.restartsInPlace(.noAnswer))
precondition(CaptureRestart.delays == [0.25, 1, 2, 4, 8, 15] && CaptureRestart.maxTries == 6)
precondition(CaptureRestart.lasted == 10)
precondition(CaptureRestart.words(0.25) == "0.25 s" && CaptureRestart.words(5) == "5 s")
precondition(CaptureRestart.codeWords(domain: ordinaryDomain, code: -3821) == "SCStreamErrorDomain -3821")
precondition(CaptureRestart.inParens(nil) == "" && CaptureRestart.inParens("C") == " (C)"
    && CaptureRestart.inParens("C", joined: ", ") == ", C")

let live = CaptureRestart.Context(devices: 1, locked: false, quitting: false)

// A stop macOS caused restarts the source in place on the schedule.
var rule = CaptureRestart()
rule.selectBegan(at: 1000)
var stop = rule.stopped(.system, code: "SCStreamErrorDomain -3821", wanted: .desktop,
                         what: "the whole desktop", context: live, at: 1020)
precondition(!stop.deselect && stop.tryIn == 0.25 && rule.tries == 0)
precondition(stop.line == "Capture: macOS stopped it (SCStreamErrorDomain -3821);"
    + " starting the whole desktop again in 0.25 s (try 1 of 6).")
precondition(rule.note == "macOS stopped the capture. Starting it again…")
precondition(rule.recheck(plan: rule.plan, context: live) == nil)
precondition(rule.recheck(plan: rule.plan + 99, context: live) == CaptureRestart.Decision())
let firstPlan = rule.plan
let (number, _) = rule.due(plan: firstPlan, context: live, at: 1020.25)
precondition(number == 1 && rule.tries == 1)
precondition(rule.due(plan: firstPlan + 99, context: live, at: 0).tryNumber == nil)

// A failed try schedules the next wait; the sixth failure gives up.
var failed = rule.tried(.failed(.gone, code: nil), context: live, at: 1021)
precondition(failed.tryIn == 1 && !failed.deselect)
precondition(failed.line == "Capture: the whole desktop didn't start again (what it captured is gone);"
    + " trying again in 1 s (try 2 of 6).")
for wait in [2.0, 4.0, 8.0, 15.0] as [TimeInterval] {
    let (n, _) = rule.due(plan: rule.plan, context: live, at: 0)
    precondition(n != nil)
    let next = rule.tried(.failed(.gone, code: nil), context: live, at: 0)
    precondition(next.tryIn == wait)
}
let (last, _) = rule.due(plan: rule.plan, context: live, at: 0)
precondition(last == 6)
let gaveUp = rule.tried(.failed(.gone, code: nil), context: live, at: 1031)
precondition(gaveUp.tryIn == nil && gaveUp.deselect && rule.tries == 6)
precondition(gaveUp.line?.hasPrefix("Capture: gave up on the whole desktop after 6 tries in ") == true
    && gaveUp.line?.hasSuffix("(what it captured is gone). A pick on a device tries again.") == true)
// A display change after giving up tries again at once; a pick of another source ended plans.
precondition(rule.note == "The capture couldn't start again. Pick a window on the device to try again.")
var rescue = rule.displaysChanged(context: live, at: 1100)
precondition(rescue.tryIn == 0 && rule.tries == 5)
precondition(rescue.line == "Capture: the displays changed; trying the whole desktop again.")
var samePick = CaptureRestart()
samePick.selectBegan(at: 1100)
_ = samePick.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop", context: live, at: 1100)
samePick.picked(.desktop)
precondition(samePick.phase == .trying)
rule.picked(.window(42))
precondition(rule.phase == .idle)

// A stream that runs again ends the plan and says so; a quick second stop stays in the count.
var rerun = CaptureRestart()
rerun.selectBegan(at: 1000)
_ = rerun.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop", context: live, at: 1000)
_ = rerun.due(plan: rerun.plan, context: live, at: 1000)
let back = rerun.tried(.started, context: live, at: 1001)
precondition(back.line == "Capture: the whole desktop streams again, 1 s after the capture stopped (try 1 of 6).")
precondition(rerun.phase == .idle)
rerun.selectBegan(at: 1001)
let quick = rerun.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop",
                           context: live, at: 1006)
precondition(rerun.tries == 1 && quick.tryIn == 1)
precondition(quick.line == "Capture: macOS stopped it; starting the whole desktop again in 1 s (try 2 of 6).")
for _ in 0..<4 {
    _ = rerun.due(plan: rerun.plan, context: live, at: 0)
    _ = rerun.tried(.failed(.system, code: nil), context: live, at: 0)
}
_ = rerun.due(plan: rerun.plan, context: live, at: 0)
_ = rerun.tried(.started, context: live, at: 2000)
let keepsStopping = rerun.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop",
                                  context: live, at: 2003)
precondition(keepsStopping.deselect && keepsStopping.tryIn == nil)
precondition(keepsStopping.line?.hasSuffix("macOS keeps stopping it. A pick on a device tries again.") == true)
precondition(rerun.note == "macOS keeps stopping the capture. Pick a window on the device to try again.")

// A capture service that never answers deselects first and, spent, says to reopen the app.
var silent = CaptureRestart()
silent.selectBegan(at: 2000)
let silentStop = silent.stopped(.noAnswer, code: nil, wanted: .desktop, what: "the whole desktop",
                                context: live, at: 2005)
precondition(silentStop.deselect && silentStop.tryIn == 0.25)
precondition(silent.note == "macOS's screen capture was interrupted. Starting it again…")
for _ in 0..<5 {
    _ = silent.due(plan: silent.plan, context: live, at: 0)
    _ = silent.tried(.failed(.noAnswer, code: nil), context: live, at: 0)
}
_ = silent.due(plan: silent.plan, context: live, at: 0)
let silentGaveUp = silent.tried(.failed(.noAnswer, code: nil), context: live, at: 0)
precondition(silentGaveUp.deselect)
precondition(silentGaveUp.line?.hasSuffix("macOS's screen capture isn't answering."
    + " Quit and reopen AppShare to stream again.") == true)
precondition(silent.note == "macOS's screen capture isn't answering. Quit and reopen AppShare to stream again.")

// A person's stop and a refusal wait for a pick; a lock, no devices, or quitting selects nothing.
var held = CaptureRestart()
let person = held.stopped(.person, code: "SCStreamErrorDomain -3817", wanted: .desktop,
                          what: "the whole desktop", context: live, at: 3000)
precondition(person.deselect && person.tryIn == nil)
precondition(person.line == "Capture: stopped on this Mac, not by macOS (SCStreamErrorDomain -3817);"
    + " AppShare won't start it again until a device picks something.")
precondition(held.note == "Screen sharing was stopped on this Mac. Pick a window on the device to stream again.")
held.picked(.desktop)
precondition(held.phase == .idle)
held.selectBegan(at: 3001)
let refused = held.stopped(.permission, code: nil, wanted: .window(7), what: "window 7",
                            context: live, at: 3002)
precondition(refused.deselect && refused.line == "Capture: AppShare may not record the screen;"
    + " AppShare won't start it again until it may.")
precondition(held.note == "AppShare can't record the screen. Allow it in System Settings › Privacy & Security ›"
    + " Screen & System Audio Recording.")
let dark = CaptureRestart.Context(devices: 1, locked: true, quitting: false)
let lockedStop = held.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop",
                              context: dark, at: 3003)
precondition(lockedStop.deselect && lockedStop.tryIn == nil && lockedStop.line == CaptureRestart.lockedLine)
let empty = CaptureRestart.Context(devices: 0, locked: false, quitting: false)
let alone = held.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop",
                         context: empty, at: 3004)
precondition(alone.deselect && alone.tryIn == nil && alone.line == nil)
let leaving = CaptureRestart.Context(devices: 1, locked: false, quitting: true)
precondition(held.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop",
                          context: leaving, at: 3005) == CaptureRestart.Decision())
held.selectBegan(at: 3006)
_ = held.stopped(.system, code: nil, wanted: .desktop, what: "the whole desktop", context: live, at: 3006)
precondition(held.due(plan: held.plan, context: dark, at: 3007).tryNumber == nil)
precondition(held.started(at: 3008).line == nil)

// The Desktop with no display waits for one instead of spending tries.
var headless = CaptureRestart()
headless.selectBegan(at: 4000)
_ = headless.stopped(.gone, code: nil, wanted: .desktop, what: "the whole desktop", context: live, at: 4000)
let noDisplay = headless.tried(.noDisplay, context: live, at: 4000)
precondition(noDisplay.deselect && headless.phase == .waitingForDisplay)
precondition(noDisplay.line == "Capture: no display is on; the whole desktop starts again when one is.")
precondition(headless.note == "No display is on. The desktop streams again when one is.")
let displaysBack = headless.displaysChanged(context: live, at: 4100)
precondition(displaysBack.tryIn == 0)
precondition(displaysBack.line == "Capture: the displays changed; trying the whole desktop again.")
precondition(headless.displaysChanged(context: live, at: 4101).tryIn == nil)
print("Capture restart: causes, schedule, recount, giving up, picks, locks and display waits passed.")
