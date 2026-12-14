"""Mutants of FramePacing's rules for a home viewer without credit (the loss that remains of
Saffsanity/sill#442): A, deltas follow a large keyframe; B, a keyframe still being taken is not
late for its own size; C, one early repeat; D, the time cap counts from the keyframe's taking;
R, home requests are spaced. Each changes FramePacing.swift in one place and must
fail the check. usage: mutants.py ROOT"""
import os, subprocess, sys, tempfile
ROOT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(ROOT, "Sources/SillHost/FramePacing.swift")
WIRE = os.path.join(ROOT, "Sources/StreamProtocol/StreamMessage.swift")
M = [
    ("A removed: no delta follows a keyframe",
     "let follows = slack.map { backlog.bytes - backlog.homeKeyframeBytes + frameBytes <= $0 } ?? false", "let follows = false"),
    ("A: no bound on what waits beyond the keyframe",
     "let follows = slack.map { backlog.bytes - backlog.homeKeyframeBytes + frameBytes <= $0 } ?? false", "let follows = slack != nil"),
    ("A: the incoming follower does not count toward the bound",
     "backlog.bytes - backlog.homeKeyframeBytes + frameBytes <= $0", "backlog.bytes - backlog.homeKeyframeBytes <= $0"),
    ("A: the whole keyframe as slack", "min(followSlack, keyframe / 2)", "min(followSlack, keyframe)"),
    ("A: no cap on the slack", "min(followSlack, keyframe / 2)", "keyframe / 2"),
    ("A: small keyframes followed too", "return keyframe > awayBudget ? min(", "return keyframe > 0 ? min("),
    ("A: the wake never ends",
     "return backlog.sinceKeyframe.map { $0 < wake } == true ? backlog.takenKeyframeBytes : 0",
     "return backlog.sinceKeyframe != nil ? backlog.takenKeyframeBytes : 0"),
    ("A: no wake after the keyframe is taken",
     "return backlog.sinceKeyframe.map { $0 < wake } == true ? backlog.takenKeyframeBytes : 0", "return 0"),
    ("A: the wake ignores how long the keyframe took", "let wake = max(followWake, backlog.keyframeTook)", "let wake = followWake"),
    ("A: no least wake", "let wake = max(followWake, backlog.keyframeTook)", "let wake = backlog.keyframeTook"),
    ("A: a stream's first keyframe followed", "state.followable = !away && !state.awaitingFirst", "state.followable = !away"),
    ("A: overlapping small home keys count as one large key",
     "if backlog.homeKeyframeBytes > 0 { return backlog.homeKeyframeBytes }",
     "if backlog.keyframeBytes > 0 { return backlog.keyframeBytes }"),
    ("B removed: a keyframe still being taken is late after a second",
     "let late = backlog.oldestWait >= limit", "let late = backlog.oldestWait >= 1"),
    ("B: no hard limit", "slack == nil || backlog.framesBeforeHomeKeyframe ? 1 : keyframeLimit",
     "slack == nil || backlog.framesBeforeHomeKeyframe ? 1 : TimeInterval.infinity"),
    ("B: an outstanding key gives its preceding frames more time",
     "slack == nil || backlog.framesBeforeHomeKeyframe ? 1 : keyframeLimit", "slack == nil ? 1 : keyframeLimit"),
    ("C removed: no early repeat", "                        state.repeatsEarly = true\n", ""),
    ("C: every repeat early", "            recoveryRequestedAt = uptime\n            repeatsEarly = false\n",
     "            recoveryRequestedAt = uptime\n"),
    ("C: an ordinary retry can still leave the one-off loss armed",
     "            if recoveryRequestedAt != nil { oneOffLoss = false }\n", ""),
    ("C: an unanswered request repeats early", "let delay = early ? FramePacing.earlyRepeatDelay : 2",
     "let delay = early || oneOffLoss ? FramePacing.earlyRepeatDelay : 2"),
    ("C: a repeated loss repeats early", "state.oneOffLoss = oneOff && !behindSmall", "state.oneOffLoss = !late && !behindSmall"),
    ("C: a loss behind a small keyframe repeats early", "state.oneOffLoss = oneOff && !behindSmall", "state.oneOffLoss = oneOff"),
    ("C: a taken small keyframe no longer counts after its wake",
     "(1...awayBudget).contains(lastKeyframe)", "(1...awayBudget).contains(recentKeyframe(backlog))"),
    ("C: the combined bytes of overlapping keys determine early recovery",
     "let lastKeyframe = backlog.homeKeyframeBytes > 0 ? backlog.homeKeyframeBytes : backlog.takenKeyframeBytes",
     "let lastKeyframe = backlog.keyframeBytes > 0 ? backlog.keyframeBytes : backlog.takenKeyframeBytes"),
    ("C: an early repeat can be spent with video waiting",
     "legacyHome && backlog.frames == 0 && (repeatsEarly || (quickArmed && quickLeft > 0))",
     "legacyHome && (repeatsEarly || (quickArmed && quickLeft > 0))"),
    ("C: paired and away recovery can use a legacy early repeat",
     "legacyHome && backlog.frames == 0 && (repeatsEarly || (quickArmed && quickLeft > 0))",
     "backlog.frames == 0 && (repeatsEarly || (quickArmed && quickLeft > 0))"),
    ("C: clearing legacy eligibility leaves an unanswered loss",
     "            oneOffLoss = false\n            repeatsEarly = false\n",
     "            repeatsEarly = false\n"),
    ("C: an admitted keyframe keeps the early repeat",
     "            let kept = quickLeft\n            clearEarlyRecovery()\n",
     "            let kept = quickLeft\n"),
    ("C: a restart keeps the early repeat",
     "            clearEarlyRecovery()\n        }\n\n        mutating func admittedKeyframe",
     "        }\n\n        mutating func admittedKeyframe"),
    ("C: early beside a healthy home viewer", "if besideHealthyHome { return", "if besideHealthyHome, !early { return"),
    ("C: the spacing ignores the early repeat", "return now - lastRequest >= (early ? earlyRepeatDelay : 2)",
     "return now - lastRequest >= 2"),
    ("D removed: no time cap", "let capped = !away && backlog.homeKeyframeBytes == 0 && backlog.lateWait > homeLate",
     "let capped = false"),
    ("D: the cap counts from the frame's hand time", "backlog.lateWait > homeLate", "backlog.oldestWait > homeLate"),
    ("D: the cap applies while a keyframe is in flight",
     "let capped = !away && backlog.homeKeyframeBytes == 0 && backlog.lateWait > homeLate",
     "let capped = !away && backlog.lateWait > homeLate"),
    ("R removed: no spacing between requests",
     "if let last = lastRequestAt, now - last < FramePacing.keyframeSpacing { return false }",
     "if let last = lastRequestAt, now - last < 0 { return false }"),
    ("R: no wait for another home viewer's keyframe",
     "if otherHomeKeyframeInFlight, let keyframe = lastKeyframeAt,",
     "if false, let keyframe = lastKeyframeAt,"),
    ("R: the in-flight wait never ends", "now - keyframe < FramePacing.inFlightKeyframeWait", "true"),
    ("R: a stream stop keeps the wait", "            lastRequestAt = nil\n            lastKeyframeAt = nil\n", ""),
]
source = open(F).read()
caught = 0
for name, old, new in M:
    if source.count(old) != 1:
        print(f"{name}: NOT APPLIED ({source.count(old)} places)"); continue
    with tempfile.TemporaryDirectory() as t:
        mutant = os.path.join(t, "FramePacing.swift"); open(mutant, "w").write(source.replace(old, new))
        exe = os.path.join(t, "check")
        subprocess.run(["swiftc", "-O", mutant, WIRE, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if not os.path.exists(exe): print(f"{name}: did not compile"); continue
        out = subprocess.run([exe], capture_output=True, text=True).stdout
        fails = [l for l in out.splitlines() if l.startswith("FAIL")]
        print(f"{name}: {'caught (' + fails[0][6:110] + ')' if fails else 'NOT CAUGHT'}")
        caught += bool(fails)
print(f"{caught} of {len(M)} mutants caught")
sys.exit(0 if caught == len(M) else 1)
