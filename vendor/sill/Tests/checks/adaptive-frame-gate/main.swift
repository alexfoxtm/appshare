import Foundation

var checks = 0
var failures = 0
func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition { failures += 1; print("FAIL: \(message)") }
}

struct Playback {
    var gate: AdaptiveFrameGate<Int>
    var submitted: [(frame: Int, at: TimeInterval)] = []
    /// When each offered picture was captured, and the rate the gate admitted at then, so a
    /// delivery's hold can be checked against the interval that applied to it.
    var offered: [Int: TimeInterval] = [:]
    var admittedAt: [Int: Int] = [:]
    var deadline: TimeInterval?

    init(bundle: String?, ceiling: Int = 60) {
        gate = AdaptiveFrameGate(bundleID: bundle, ceiling: ceiling, now: 0)
    }

    mutating func apply(_ delivery: AdaptiveFrameGate<Int>.Delivery, now: TimeInterval) {
        switch delivery {
        case .submit(let frame):
            submitted.append((frame, now))
            deadline = nil
        case .wait(let until):
            deadline = until
        case .none:
            deadline = nil
        }
    }

    mutating func advance(to now: TimeInterval) {
        while let due = deadline, due <= now {
            apply(gate.wake(now: due), now: due)
        }
    }

    mutating func offer(_ frame: Int, damage: Double?, now: TimeInterval) {
        advance(to: now)
        offered[frame] = now
        admittedAt[frame] = gate.rate
        apply(gate.offer(frame, damage: damage, now: now), now: now)
    }

    /// The longest any delivered picture waited between capture and hand-over.
    var worstHold: TimeInterval {
        submitted.compactMap { entry in offered[entry.frame].map { entry.at - $0 } }.max() ?? 0
    }
}

/// No delivered picture may wait longer than one admission interval after it was captured.
func checkHoldBound(_ playback: Playback, _ label: String, epsilon: TimeInterval = 1e-6) {
    for entry in playback.submitted {
        guard let captured = playback.offered[entry.frame], let rate = playback.admittedAt[entry.frame] else { continue }
        let interval = 1.0 / Double(rate)
        check(entry.at - captured <= interval + epsilon,
              "\(label): frame \(entry.frame) was held \(entry.at - captured) s, over one \(rate) fps interval")
    }
}

func mainPath() {
    var quiet = Playback(bundle: "com.anthropic.claudefordesktop")
    for frame in 0...360 {
        quiet.offer(frame, damage: 0.01, now: Double(frame) / 60)
        check(quiet.gate.rate <= quiet.gate.ceiling, "quiet input never exceeds the stream ceiling")
    }
    check(quiet.gate.rate == 12, "sustained small text-app repaints settle at 12 fps")
    check(quiet.submitted.count < 230, "quiet repaints submit substantially fewer frames than 361 captures")
    quiet.advance(to: 6.1)
    check(quiet.submitted.last?.frame == 360, "the final captured picture is submitted without another capture")
    check((quiet.submitted.last?.at ?? .infinity) <= 6 + 1.0 / 12.0,
          "the final picture reaches the encoder within one quiet cadence interval")
    for pair in zip(quiet.submitted, quiet.submitted.dropFirst()) {
        check(pair.0.frame < pair.1.frame, "only increasingly fresh pictures are submitted")
        check(pair.1.at - pair.0.at >= 1.0 / 60.0 - 1e-12, "ordinary submission respects 60 fps")
    }

    quiet.apply(quiet.gate.boost(now: 6.2), now: 6.2)
    check(quiet.gate.rate == 60, "accepted input restores full permitted cadence immediately")
    quiet.offer(361, damage: 0.001, now: 6.201)
    check(quiet.submitted.last?.frame == 361 && quiet.submitted.last?.at == 6.201,
          "the next capture after idle input is submitted immediately")
    quiet.offer(362, damage: 0.001, now: 6.205)
    check(quiet.submitted.last?.frame == 361, "input boost does not overrun the configured ceiling")
    quiet.advance(to: 6.23)
    check(quiet.submitted.last?.frame == 362, "a final input frame also has a trailing delivery")

    var browser = Playback(bundle: "com.apple.Safari")
    var unknown = Playback(bundle: "example.unknown")
    var video = Playback(bundle: "com.google.Chrome")
    for frame in 0...180 {
        let now = Double(frame) / 60
        browser.offer(frame, damage: 0.01, now: now)
        unknown.offer(frame, damage: 0.01, now: now)
        video.offer(frame, damage: 0.06, now: now)
    }
    check(browser.gate.rate == 24, "small browser repaints use the conservative 24 fps floor")
    check(unknown.gate.rate == 30 && unknown.submitted.count < 181,
          "a quiet app outside the built-in profiles uses 30 fps and submits fewer frames")
    for frame in 181...191 { unknown.offer(frame, damage: 0.06, now: Double(frame) / 60) }
    check(unknown.gate.rate == 60, "sustained motion restores full cadence in the same app")
    check(video.gate.rate == 60, "sustained moderate browser motion retains full cadence")

    browser.offer(181, damage: 0.16, now: 3.1)
    check(browser.gate.rate == 60, "large picture damage restores full cadence immediately")
    browser.apply(browser.gate.setCeiling(15, now: 3.2), now: 3.2)
    check(browser.gate.rate == 15 && browser.gate.ceiling == 15 && !browser.gate.needsDamage,
          "a network/viewer ceiling below the quiet rate makes damage analysis unnecessary")
    for frame in 182...362 { browser.offer(frame, damage: 0.01, now: 3.3 + Double(frame - 182) / 60) }
    check(browser.gate.rate == 15, "a quiet floor cannot exceed a lower network ceiling")
    browser.apply(browser.gate.setCeiling(60, now: 6.4), now: 6.4)
    check(browser.gate.rate == 60 && browser.gate.needsDamage,
          "an increased stream limit starts at full cadence and resumes adaptive damage analysis")
    print("adaptive-frame-gate: quiet-to-active cadence, stream limits and trailing picture passed (\(quiet.submitted.count) pictures from 363 captures)")
}

func failurePath() {
    var gate = AdaptiveFrameGate<Int>(bundleID: "com.apple.TextEdit", ceiling: 60, now: 0)
    var lastSubmitted = -1
    for frame in 0...180 {
        if case .submit(let sent) = gate.offer(frame, damage: 0, now: Double(frame) / 60) { lastSubmitted = sent }
    }
    check(gate.rate == 12, "recovery scenario first reaches quiet cadence")
    let pending = 181
    let held = gate.offer(pending, damage: 0, now: 3.001)
    var due: Double?
    if case .wait(let until) = held { due = until }
    check(due != nil && lastSubmitted < pending, "the newest complete picture can be pending at recovery")
    let invalidClock = gate.offer(999, damage: 1, now: .nan)
    let oldClock = gate.offer(998, damage: 1, now: 2)
    let repeatedClock = gate.offer(997, damage: 1, now: 3.001)
    if case .none = invalidClock {} else { check(false, "NaN capture must not be admitted") }
    if case .none = oldClock {} else { check(false, "old capture must not be admitted") }
    if case .none = repeatedClock {} else { check(false, "same-instant capture must not replace pending pixels") }
    let forced = gate.boost(now: 3.002, forcePending: true)
    if case .submit(let frame) = forced {
        check(frame == pending, "recovery flushes the newest accepted picture")
    } else {
        check(false, "recovery must force an available complete picture before IDR")
    }
    if case .none = gate.wake(now: due ?? 3.1) {} else { check(false, "a retired cadence wake cannot replay the recovery frame") }

    // Missing or malformed capture metadata promotes instead of treating an unknown picture as quiet.
    var metadata = Playback(bundle: nil)
    for frame in 0...180 { metadata.offer(frame, damage: 0, now: Double(frame) / 60) }
    check(metadata.gate.rate == 30, "the default profile uses known quiet damage without a bundle ID")
    metadata.offer(181, damage: nil, now: 3.1)
    check(metadata.gate.rate == 60, "missing damage metadata restores full cadence")
    for frame in 182...362 { metadata.offer(frame, damage: 0, now: 3.2 + Double(frame - 182) / 60) }
    metadata.offer(363, damage: -.infinity, now: 6.3)
    check(metadata.gate.rate == 60, "malformed damage metadata restores full cadence")

    // An armed link probe preserves the existing viewer cadence clock and the newest picture.
    var probe = AdaptiveFrameGate<Int>(bundleID: "com.apple.TextEdit", ceiling: 24, now: 0)
    if case .submit(1) = probe.offer(1, damage: 0, now: 0.01) {} else { check(false, "first probe fixture frame") }
    _ = probe.offer(2, damage: 0, now: 0.02)
    if case .wait(let due) = probe.setFullCadence(true, now: 0.025) {
        check(due >= 0.01 + 1.0 / 24.0, "probe promotion does not bypass the viewer ceiling")
        if case .submit(2) = probe.wake(now: due) {} else { check(false, "probe promotion retains the newest picture") }
    } else {
        check(false, "probe promotion must keep waiting for the allowed frame instant")
    }

    // A cancelled capture retains no frame and all old callbacks become inert.
    final class Picture {}
    var retired = AdaptiveFrameGate<Picture>(bundleID: "com.apple.TextEdit", ceiling: 1, now: 0)
    _ = retired.offer(Picture(), damage: 0, now: 0)
    var newest: Picture? = Picture()
    weak var released: Picture?
    released = newest
    _ = retired.offer(newest!, damage: 0, now: 0.1)
    newest = nil
    check(released != nil, "a pending complete picture stays alive for trailing delivery")
    retired.cancel()
    check(released == nil, "cancelling releases the pending picture")
    if case .none = retired.wake(now: 1) {} else { check(false, "cancelled timer must be inert") }
    if case .none = retired.boost(now: 2, forcePending: true) {} else { check(false, "cancelled recovery must be inert") }
    if case .none = retired.setCeiling(60, now: 3) {} else { check(false, "changing a retired gate cannot revive it") }
    if case .none = retired.offer(Picture(), damage: 1, now: 4) {} else { check(false, "late capture cannot revive a retired gate") }
    print("adaptive-frame-gate: forced recovery, malformed metadata and retired callbacks passed")
}

func traces() {
    // Static text: nothing but a caret or a small label repainting.
    var text = Playback(bundle: "com.apple.TextEdit")
    for frame in 0...360 { text.offer(frame, damage: 0.004, now: Double(frame) / 60) }
    text.advance(to: 6.2)
    check(text.gate.rate == 12, "static text settles at the 12 fps text floor")
    check(text.gate.counters.rateChanges >= 1, "settling to the text floor is counted as a rate transition")
    check(text.gate.counters.holds > 0 && text.gate.counters.heldSeconds > 0,
          "the gate counts delivered pictures and their hold time")
    checkHoldBound(text, "static text")

    // Scrolling: a steady band of damage.
    var scrolling = Playback(bundle: "com.apple.TextEdit")
    for frame in 0...240 { scrolling.offer(frame, damage: 0.08, now: Double(frame) / 60) }
    scrolling.advance(to: 4.2)
    check(scrolling.gate.rate == 60, "sustained scrolling keeps the full permitted cadence")
    checkHoldBound(scrolling, "scrolling")

    // Embedded video in a browser: moderate damage, repeated.
    var video = Playback(bundle: "com.apple.Safari")
    for frame in 0...240 { video.offer(frame, damage: 0.06, now: Double(frame) / 60) }
    video.advance(to: 4.2)
    check(video.gate.rate == 60, "embedded video retains full cadence through its motion window")
    checkHoldBound(video, "embedded video")

    // Mixed quiet -> scroll -> quiet: down, up, and down again on one gate.
    var mixed = Playback(bundle: "com.apple.TextEdit")
    var frame = 0
    func run(_ count: Int, damage: Double) {
        for _ in 0..<count {
            mixed.offer(frame, damage: damage, now: Double(frame) / 60)
            frame += 1
        }
    }
    run(240, damage: 0.004)
    check(mixed.gate.rate == 12, "mixed trace: quiet first settles at the text floor")
    run(180, damage: 0.09)
    check(mixed.gate.rate == 60, "mixed trace: scrolling restores full cadence")
    run(360, damage: 0.004)
    mixed.advance(to: Double(frame) / 60 + 0.2)
    check(mixed.gate.rate == 12, "mixed trace: quiet after scrolling settles at the floor again")
    checkHoldBound(mixed, "mixed")

    // Input boost: a pending picture is handed over at the input instant once its interval is up,
    // and a recovery flush takes it at the input instant even earlier.
    var input = Playback(bundle: "com.apple.TextEdit")
    for frame in 0...180 { input.offer(frame, damage: 0, now: Double(frame) / 60) }
    check(input.gate.rate == 12, "input trace starts at the text floor")
    input.offer(181, damage: 0, now: 3.02)
    check(input.deadline != nil && input.submitted.last?.frame != 181,
          "input trace: the newest picture is pending before the input arrives")
    if let deadline = input.deadline {
        check(deadline <= 3.02 + 1.0 / 12.0 + 1e-9, "the trailing wake is never later than one interval")
        input.apply(input.gate.boost(now: deadline), now: deadline)
        check(input.submitted.last?.frame == 181 && input.submitted.last?.at == deadline,
              "accepted input at the wake instant flushes the pending picture there")
        let next = deadline + 0.004
        input.offer(182, damage: 0, now: next)
        if let wake = input.deadline {
            let forcedAt = next + 0.001
            check(forcedAt < wake, "input trace: the recovery instant is before the trailing wake")
            input.apply(input.gate.boost(now: forcedAt, forcePending: true), now: forcedAt)
            check(input.submitted.last?.frame == 182 && input.submitted.last?.at == forcedAt,
                  "keyframe recovery flushes the pending picture at the recovery instant")
        } else {
            check(false, "input trace: a pending picture must have a wake")
        }
    } else {
        check(false, "input trace: a pending picture must have a wake")
    }

    // Hard hold cap: a ceiling drop while a picture waits must not stretch its hold past the
    // interval it was captured at, whatever the trailing wake says.
    var capped = Playback(bundle: nil)
    capped.offer(0, damage: 0, now: 0.01)
    capped.offer(1, damage: 0, now: 0.02)
    check(capped.deadline != nil, "cap trace: the second picture is pending")
    let capWake = 0.02 + 1.0 / 60.0 + AdaptiveFrameGate<Int>.holdSlack
    capped.apply(capped.gate.setCeiling(12, now: 0.021), now: 0.021)
    capped.apply(capped.gate.wake(now: capWake), now: capWake)
    check(capped.submitted.last?.frame == 1 && capped.submitted.last?.at == capWake,
          "a ceiling drop cannot stretch a pending picture past its capture-time interval")

    // Display profile: a whole display has no app bundle, so the standard 30 fps quiet floor.
    var displayGate = AdaptiveFrameGate<Int>.display(ceiling: 60, now: 0)
    for frame in 0...360 { _ = displayGate.offer(frame, damage: 0.01, now: Double(frame) / 60) }
    check(displayGate.rate == 30, "a whole display settles at the 30 fps display floor")

    // Ceiling flapping: alternating quiet and heavy damage must not oscillate the rate.
    var flap = Playback(bundle: "example.unknown")
    for frame in 0...600 {
        flap.offer(frame, damage: frame % 4 < 2 ? 0.01 : 0.2, now: Double(frame) / 60)
        check(flap.gate.rate <= flap.gate.ceiling, "alternating damage never exceeds the ceiling")
    }
    flap.advance(to: 10.2)
    check(flap.gate.counters.rateChanges <= 8,
          "alternating damage changes the rate a bounded number of times (\(flap.gate.counters.rateChanges))")
    check(flap.gate.rate == 60, "alternating damage ends at the ceiling")
    checkHoldBound(flap, "alternating damage")

    print("adaptive-frame-gate: text, scrolling, video, mixed, input-boost and flapping traces passed")
}

func holdCounters() {
    // A hand-over at once is delivered, never held: no nonzero hold is reported for it.
    var prompt = AdaptiveFrameGate<Int>(bundleID: nil, ceiling: 60, now: 0)
    for frame in 0...59 { _ = prompt.offer(frame, damage: nil, now: Double(frame) * 0.02) }
    check(prompt.counters.delivered == 60, "every immediate hand-over is delivered")
    check(prompt.counters.holds == 0 && prompt.counters.heldSeconds == 0,
          "an immediate hand-over is not reported as a hold")

    // One that waits is both: delivered once, and held once for its wait.
    var waited = AdaptiveFrameGate<Int>(bundleID: nil, ceiling: 60, now: 0)
    if case .submit = waited.offer(0, damage: nil, now: 0) {} else { check(false, "the first picture is immediate") }
    _ = waited.offer(1, damage: nil, now: 0.001)
    _ = waited.wake(now: 1.0 / 60.0)
    check(waited.counters.delivered == 2, "the held picture is delivered too")
    check(waited.counters.holds == 1 && waited.counters.heldSeconds > 0,
          "only the picture that waited is counted as held")
    check(waited.counters.holds <= waited.counters.delivered, "holds are a part of what was delivered")
    print("adaptive-frame-gate: delivered and held are counted apart")
}

mainPath()
failurePath()
traces()
holdCounters()
print("adaptive-frame-gate: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
