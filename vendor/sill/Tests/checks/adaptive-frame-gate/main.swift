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
        apply(gate.offer(frame, damage: damage, now: now), now: now)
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

mainPath()
failurePath()
print("adaptive-frame-gate: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
