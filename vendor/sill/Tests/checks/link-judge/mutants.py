"""Mutants of Sources/SillHost/LinkJudge.swift (docs/remote-bundle-plan.md H10): each changes it in one
place, is compiled with the check by build.sh and must make it fail. usage: mutants.py ROOT
(The plan's "the first-keyframe wait counted" is StreamServer's rule, not the judge's: the pacing
harness's slowkfB case catches it, H11.)"""
import os, subprocess, sys, tempfile
ROOT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(ROOT, "Sources/SillHost/LinkJudge.swift")
MUTANTS = [
    ("LJ1 behind at 2 short of 5", "static let window = 5, shortToBehind = 3,", "static let window = 5, shortToBehind = 2,"),
    ("LJ2 fine after 4 clean", "cleanToFine = 5, stallSeconds = 3", "cleanToFine = 4, stallSeconds = 3"),
    ("LJ3 still seconds as short", "s.withheld >= 3 && 10 * s.withheld >= s.sent + s.withheld", "(s.withheld >= 3 || s.sent == 0) && 10 * s.withheld >= s.sent + s.withheld"),
    ("LJ4 > for >=", "s.withheld >= 3 && 10 * s.withheld >= s.sent + s.withheld", "s.withheld >= 3 && 10 * s.withheld > s.sent + s.withheld"),
    ("LJ5 0.8 for 0.7", "static let headroom = 0.7", "static let headroom = 0.8"),
    ("LJ6 fps ignored", "pick = lower.last { Double($0) * Double(max(fps, 1)) / 60 <= budget } ?? lower[0]", "pick = lower.last { Double($0) <= budget } ?? lower[0]"),
    ("LJ7 Standard never suggested", "return (pick, pick == QualityPreset.low.rawValue && retina ? 1 : nil)", "return (pick, nil)"),
    ("LJ8 stalled without the silence", "let dead = s.taken == 0 && s.waiting > 0 && !s.heard", "let dead = s.taken == 0 && s.waiting > 0"),
    ("LJ9 the median for the mean", "let mean = Double(measured.reduce(0) { $0 + $1.taken }) / Double(measured.count)", "let mean = Double(measured.map(\\.taken).sorted()[measured.count / 2])"),
    ("LJ10 a stall ends only when bytes are taken", "            if !dead { state = shorts >= Self.shortToBehind ? .behind : .fine }", "            if s.taken > 0 { state = shorts >= Self.shortToBehind ? .behind : .fine }"),
    ("LJ11 stalled after 2 s", "cleanToFine = 5, stallSeconds = 3", "cleanToFine = 5, stallSeconds = 2"),
    ("LJ12 the carried rate from 2 seconds", "static let measureWaiting = 16 * 1024, measureNeeded = 3", "static let measureWaiting = 16 * 1024, measureNeeded = 2"),
    ("LJ13 a second with exactly 16 KB waiting not measured", "recent.filter { $0.waiting >= Self.measureWaiting }", "recent.filter { $0.waiting > Self.measureWaiting }"),
    ("LJ14 a reset not marked", "Verdict(state: .fine, withheld: 0, offered: 0, carriedKbps: nil, waiting: 0, reset: true)", "Verdict(state: .fine, withheld: 0, offered: 0, carriedKbps: nil, waiting: 0, reset: false)"),
    ("LJ15 no report when the rate is first measured", "        if let now = carried, reportedCarried.map({ Double(abs(now - $0)) >= Self.carriedMove * Double($0) }) ?? true {\n            reportedCarried = now\n            return verdict\n        }\n", ""),
    ("LJ16 a stall always ends behind", "            if !dead { state = shorts >= Self.shortToBehind ? .behind : .fine }", "            if !dead { state = .behind }"),
    ("LJ17 a suggestion at the running bitrate", ".filter { $0 < bitrate }.sorted()", ".filter { $0 <= bitrate }.sorted()"),
    ("LJ18 nothing below Low from Retina either", "guard let oneDown = lower.last else { return retina ? (bitrate, 1) : nil }", "guard let oneDown = lower.last else { return nil }"),
    ("LJ19 the window never trimmed", "        if recent.count > Self.window { recent.removeFirst(recent.count - Self.window) }\n", ""),
    ("LJ20 a report every second of a spell", "reportedCarried.map({ Double(abs(now - $0)) >= Self.carriedMove * Double($0) }) ?? true", "true"),
    ("LJ21 a rate reported once a spell, never as it moves", "reportedCarried.map({ Double(abs(now - $0)) >= Self.carriedMove * Double($0) }) ?? true", "reportedCarried.map({ _ in false }) ?? true"),
    ("LJ22 a rate reported at any move", "static let carriedMove = 0.25", "static let carriedMove = 0.05"),
    # A restart's judgement (the review of 2026-09-27): judged afresh only at another quality, or none.
    ("LJ23 every restart judged afresh", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new != old", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        true"),
    ("LJ24 only the bitrate compared", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new != old", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new?.bitrate != old?.bitrate"),
    ("LJ25 a stop keeps the judgement", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new != old", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new != nil && new != old"),
    ("LJ26 the resolution ignored", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new != old", "static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {\n        new?.bitrate != old?.bitrate || new?.fps != old?.fps"),
    # The long path's upward trial (mobile-net round 2, item A, and its review fixes A1-A4). Each restores a
    # rule of the trial before it.
    ("LJ27 the pulse at the next rung, no headroom", "static let pulseHeadroom = 0.4", "static let pulseHeadroom = 0.0"),
    ("LJ28 the pulse's flight within the old 2 x RTT window", "return max(64 * 1024, Int(Double(trial.pulse.bitrate) / 8 * (trial.floor + 0.15)))", "return max(64 * 1024, Int(Double(trial.pulse.bitrate) / 8 * 0.6 * 2))"),
    ("LJ29 an inconclusive trial doubles the wait", "        case .inconclusive:\n            target = trial.stable\n", "        case .inconclusive:\n            target = trial.stable\n            upwardWait = min(60, upwardWait * 2)\n"),
    ("LJ30 A3 promoted on 90 % of the next rung, not of the pulse", "} else if carried < Self.keptUp * offer {", "} else if carried < Self.keptUp * offer && offer < 0.9 * Double(trial.next.bitrate) {"),
    ("LJ31 no drain cooldown", "cooldownUntil = uptime + Self.drainCooldown", "cooldownUntil = uptime"),
    ("LJ32 no verdict deadline", "            guard up - end >= trial.floor + Self.verdictSlack else { return nil }\n            return finish(.congested, uptime: up)", "            return nil"),
    ("LJ33 an interrupted trial counted as congested", "if interrupted || now < trial.started { return finish(.inconclusive, uptime: up) }", "if interrupted { return finish(.congested, uptime: up) }\n        if now < trial.started { return finish(.inconclusive, uptime: up) }"),
    ("LJ34 A2 the last pulse clamped to the ceiling", "let pulse = Target(bitrate: Int(min(full, bounded))", "let pulse = Target(bitrate: min(ceiling.bitrate, Int(min(full, bounded)))"),
    ("LJ35 a pulse frame held at the flight limit ignored", "        if creditBlocked, trial.pulseEnd == nil { return finish(.congested, uptime: up) }\n", ""),
    ("LJ36 a keyframe left inside the pulse", "            probe?.keyframe = true", "            probe?.keyframe = false"),
    ("LJ37 the latest delay, not the least", "let least = window.min(by: { $0.delay < $1.delay })", "let least = window.last"),
    ("LJ38 an overdue keyframe still blocks", "$0 > keyframeRoom && $0 < keyframeInterval + 0.5", "$0 > keyframeRoom"),
    ("LJ39 a keyframe due within the pulse ignored", "static let keyframeRoom: TimeInterval = keyframeInterval - 0.7", "static let keyframeRoom: TimeInterval = keyframeInterval"),
    ("LJ40 a trial below the 360 ms floor", "let needsProbe = rttFloor >= 0.36", "let needsProbe = rttFloor >= 0.25"),
    ("LJ41 A1 the pulse not bounded by the known rate", "let pulse = Target(bitrate: Int(min(full, bounded))", "let pulse = Target(bitrate: Int(full)"),
    ("LJ42 A1 no early end at the byte budget", "if excess + Double(bytes) * 8 > Double(trial.known) * Self.excessBudget { return endPulse(uptime: up, sent: sent) }", "if false { return endPulse(uptime: up, sent: sent) }"),
    ("LJ43 A1 the wait capped at 60 s", "upwardWait = min(Self.longestWait, upwardWait * 2)", "upwardWait = min(60, upwardWait * 2)"),
    ("LJ44 A1 a double excess budget", "static let excessBudget: TimeInterval = 0.25", "static let excessBudget: TimeInterval = 0.5"),
    ("LJ45 A1 the keyframes' rate taken whole", "Int(Double($0) * Self.estimateShare)", "$0"),
    ("LJ46 A1 the latest keyframe, not the slower", ".map(\\.rate).min()", ".map(\\.rate).last"),
    ("LJ47 A1 no stale allowance for a trial's drain", "probe != nil || uptime < cooldownUntil ? Self.excessBudget : 0", "probe != nil ? Self.excessBudget : 0"),
    ("LJ48 A3 accepted at the next rung itself", "if carried >= Self.acceptMargin * Double(trial.next.bitrate) {", "if carried >= Double(trial.next.bitrate) {"),
    ("LJ49 A3 no congestion from the carried rate", "} else if carried < Self.keptUp * offer {", "} else if carried < 0.5 * offer {"),
    ("LJ50 a raised trial not re-armed", "            target = trial.stable\n            armedFloor = trial.floor\n            clean = upwardWait\n        case .inconclusive:", "            target = trial.stable\n        case .inconclusive:"),
    ("LJ51 A4 a collapse waits for the verdict", "                  carried < trial.stable.bitrate / 3 else { return nil }", "                  carried < 0 else { return nil }"),
    ("LJ52 A4 a clock stepped back read as a trial", "if interrupted || now < trial.started {", "if interrupted {"),
    ("LJ53 A4 the pulse's end on the wall clock", "return trial.startedUp + Self.pulseDuration", "return trial.started + Self.pulseDuration"),
    ("LJ54 the encoder's interval in its own units", "static func keyframeIntervalFrames(fps: Int) -> Int { fps * Int(keyframeInterval) }", "static func keyframeIntervalFrames(fps: Int) -> Int { fps * 5 }"),
    ("LJ55 a short keyframe transit ignored", "guard bits > 0, transit.isFinite else { return }", "guard bits > 0, transit > 0.005, transit.isFinite else { return }"),
    ("LJ56 A1 the budget checked after the frame that passes it", "if excess + Double(bytes) * 8 > Double(trial.known) * Self.excessBudget {", "if excess > Double(trial.known) * Self.excessBudget {"),
    ("LJ57 a trial past the 575 ms floor", "guard rttFloor <= Self.longestTrialFloor else { return nil }", "guard rttFloor <= 1 else { return nil }"),
    ("LJ58 the clean seconds restarted past the 575 ms floor", "guard rttFloor <= Self.longestTrialFloor else { return nil }", "guard rttFloor <= Self.longestTrialFloor else { clean = 0; return nil }"),
    # Jitter's false promotion (high-rtt-5m-jit60, seed 1): a promotion reads the growth with the spread.
    ("LJ59 a promotion on the reading without the spread", "let least = offer * before / (before + max(0, growth.delay) + trial.spread)", "let least = offer * before / (before + max(0, growth.delay))"),
    ("LJ60 the spread at half", "let least = offer * before / (before + max(0, growth.delay) + trial.spread)", "let least = offer * before / (before + max(0, growth.delay) + trial.spread / 2)"),
    ("LJ61 the spread from the least delay", "return (baseline, max(0, all[(all.count - 1) / 2] - baseline))", "return (baseline, max(0, all[0] - baseline))"),
    ("LJ62 an open verdict judged as before", "} else if carried >= Self.acceptMargin * Double(trial.next.bitrate) {\n            // Only the reading", "} else if carried < 0 {\n            // Only the reading"),
    ("LJ63 an open trial not repeated", "let again = !reopened", "let again = false"),
    ("LJ64 an open trial repeated every time", "let again = !reopened", "let again = true"),
]
caught = 0
for name, old, new in MUTANTS:
    src = open(F).read()
    if src.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {src.count(old)} times)"); continue
    with tempfile.TemporaryDirectory() as t:
        mf = os.path.join(t, "LinkJudge.swift"); open(mf, "w").write(src.replace(old, new, 1))
        exe = os.path.join(t, "c")
        subprocess.run([os.path.join(HERE, "build.sh"), ROOT, exe, mf], capture_output=True, text=True)
        if not os.path.exists(exe): print(f"{name}: did not compile"); continue
        r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
        failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
        if r.returncode != 0:
            caught += 1
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit status {r.returncode}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
