"""Each mutant of AdaptiveFrameGate.swift changes one admission behavior in its own copy of the
sources (under .build/checks/adaptive-frame-gate/mutants/, never the file itself); the
adaptive-frame-gate check (main.swift here) must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
GATE = "Sources/SillHost/AdaptiveFrameGate.swift"
OUT = os.path.join(ROOT, ".build", "checks", "adaptive-frame-gate", "mutants")

MUTANTS = [
    ("text apps paced like any app",
     "            case .text: 12", "            case .text: 30"),
    ("browser quiet floor below the text floor",
     "            case .browser: 24", "            case .browser: 12"),
    ("unknown app quiet floor too low",
     "            case .standard: 30", "            case .standard: 24"),
    ("damage analysis even below the quiet rate",
     "var needsDamage: Bool { !fullCadence && ceiling > profile.quietRate }",
     "var needsDamage: Bool { !fullCadence }"),
    ("a whole display profiled as a text app",
     "AdaptiveFrameGate(bundleID: nil, ceiling: ceiling, now: now)",
     "AdaptiveFrameGate(bundleID: \"com.apple.TextEdit\", ceiling: ceiling, now: now)"),
    ("a repeated capture instant replaces pixels",
     "lastFrameAt.map({ now > $0 }) ?? true", "lastFrameAt.map({ now >= $0 }) ?? true"),
    ("missing damage does not promote",
     "            previousMotion = false\n            motionSince = nil\n            promote(now: now)\n            return",
     "            previousMotion = false\n            motionSince = nil\n            return"),
    ("the motion window is twice as long",
     "motionSince.map({ now - $0 >= 0.15 })", "motionSince.map({ now - $0 >= 0.3 })"),
    ("large damage is ignored",
     "if damage >= 0.15 ||", "if damage >= 0.3 ||"),
    ("a retired gate is revived by a late capture",
     "guard active, now.isFinite, now >= lastEventAt else { return false }",
     "guard now.isFinite, now >= lastEventAt else { return false }"),
    ("a slower rate needs no settling",
     "guard lowerRate == wanted, let since = lowerRateSince else {",
     "guard lowerRate != wanted, let since = lowerRateSince else {"),
    ("a picture may wait past its capture-time interval",
     "let due = min(last + 1.0 / Double(rate), cap ?? .infinity)",
     "let due = last + 1.0 / Double(rate)"),
    ("the hold cap follows the current rate",
     "let cap = pendingSince.flatMap { since in pendingInterval.map { since + $0 + Self.holdSlack } }",
     "let cap = pendingSince.flatMap { since in Optional(since + 1.0 / Double(rate) + Self.holdSlack) }"),
    ("an immediate hand-over counted as held",
     "            if held > 0 {", "            if held >= 0 {"),
    ("cancel keeps the pending picture",
     "        active = false\n        pending = nil\n", "        active = false\n"),
    ("the hand-over instant is not recorded",
     "        lastSubmittedAt = now\n        return .submit(frame)",
     "        return .submit(frame)"),
    ("a newer offer does not replace the pending picture",
     "        pending = frame\n        pendingSince = now",
     "        if pending == nil { pending = frame }\n        pendingSince = now"),
    ("the pending picture's capture instant is not recorded",
     "        pendingSince = now\n        pendingInterval", "        pendingInterval"),
    ("a forced recovery still waits",
     "            if now < due && !force { return .wait(until: due) }",
     "            if now < due { return .wait(until: due) }"),
    ("input does not promote",
     "    mutating func boost(now: TimeInterval, forcePending: Bool = false) -> Delivery {\n"
     "        guard accepts(now) else { return .none }\n"
     "        promote(now: now)\n",
     "    mutating func boost(now: TimeInterval, forcePending: Bool = false) -> Delivery {\n"
     "        guard accepts(now) else { return .none }\n"),
    ("a stream limit change does not promote",
     "        self.ceiling = next\n        promote(now: now)\n        return delivery(now: now)",
     "        self.ceiling = next\n        return delivery(now: now)"),
    ("a delivered picture is not counted",
     "        counters.delivered += 1\n", ""),
    ("a held picture is not counted",
     "                counters.holds += 1\n", ""),
    ("held time is not counted",
     "                counters.heldSeconds += held\n", ""),
]

source = open(os.path.join(ROOT, GATE)).read()
shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times")
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(folder, exist_ok=True)
    open(os.path.join(folder, "AdaptiveFrameGate.swift"), "w").write(source.replace(old, new))
    shutil.copy(os.path.join(HERE, "main.swift"), os.path.join(folder, "main.swift"))
    build = subprocess.run(
        ["swiftc", "-O", os.path.join(folder, "AdaptiveFrameGate.swift"),
         os.path.join(folder, "main.swift"), "-o", os.path.join(folder, "check")],
        capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()[0] if build.stderr.strip() else ""
        print(f"DOES NOT COMPILE {label}: {first}")
        continue
    try:
        run = subprocess.run([os.path.join(folder, "check")], capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out")
        continue
    failures = [line for line in run.stdout.splitlines() if line.startswith("FAIL")]
    if run.returncode != 0:
        caught += 1
        first = failures[0][6:116] if failures else "no FAIL line"
        print(f"caught {label}: {len(failures)} failing, e.g. {first}")
    else:
        print(f"MISSED {label}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
