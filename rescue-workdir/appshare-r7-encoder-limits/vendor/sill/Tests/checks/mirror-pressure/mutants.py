"""Mutants of MirrorPressure's rules: backlog, withheld frames, recovery, credit evidence,
sustained readings, the once-a-second sample and generation reset. Each changes
MirrorPressure.swift in one place and must fail the check. usage: mutants.py ROOT"""
import os, subprocess, sys, tempfile
ROOT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(ROOT, "Sources/SillHost/MirrorPressure.swift")
M = [
    ("backlog ignored",
     "let backlogged = e.oldestWait >= lateSeconds || e.lateWait > lateSeconds",
     "let backlogged = false"),
    ("time cap ignored",
     "e.oldestWait >= lateSeconds || e.lateWait > lateSeconds",
     "e.oldestWait >= lateSeconds"),
    ("withheld frames ignored",
     "if backlogged || e.withheld > 0 || e.recovering",
     "if backlogged || e.recovering"),
    ("recovery ignored",
     " || e.recovering",
     ""),
    ("stale video ignored",
     " || e.creditStale",
     ""),
    ("measured congestion ignored",
     " || e.creditCongested",
     ""),
    ("unconfirmed credit counts",
     "let creditBehind = e.creditConfirmed && e.creditWindow.map { e.pendingBytes > $0 } == true",
     "let creditBehind = e.creditWindow.map { e.pendingBytes > $0 } == true"),
    ("no sustained pressure",
     "if pressuredSeconds >= MirrorPressure.sustainedSeconds { return report(true) }",
     "if pressuredSeconds >= 1 { return report(true) }"),
    ("no sustained health",
     "if healthySeconds >= MirrorPressure.sustainedSeconds { return report(false) }",
     "if healthySeconds >= 1 { return report(false) }"),
    ("idle counts as health",
     "                // No delivery to judge: idle is not health, and it keeps congestion.\n                healthySeconds = 0",
     "                // No delivery to judge: idle is not health, and it keeps congestion.\n                healthySeconds += 1"),
    ("no once-a-second guard",
     "guard second != lastSampleSecond else { return nil }",
     "guard true else { return nil }"),
    ("generation does not reset",
     "if generation != self.generation {\n                self = State()\n                self.generation = generation\n            }",
     "if self.generation == nil { self.generation = generation }"),
    ("idle reads healthy",
     "if e.offered > 0, e.withheld == 0",
     "if e.withheld == 0"),
    ("queued frames ignored for health",
     "e.queuedFrames == 0, !e.awaitingFirst",
     "!e.awaitingFirst"),
    ("first keyframe ignored for health",
     "!e.awaitingFirst,\n           e.creditWindow == nil",
     "e.creditWindow == nil"),
]
source = open(F).read()
caught = 0
for name, old, new in M:
    if source.count(old) != 1:
        print(f"{name}: NOT APPLIED ({source.count(old)} places)"); continue
    with tempfile.TemporaryDirectory() as t:
        mutant = os.path.join(t, "MirrorPressure.swift"); open(mutant, "w").write(source.replace(old, new))
        exe = os.path.join(t, "check")
        subprocess.run(["swiftc", "-O", mutant, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if not os.path.exists(exe): print(f"{name}: did not compile"); continue
        out = subprocess.run([exe], capture_output=True, text=True).stdout
        fails = [l for l in out.splitlines() if l.startswith("FAIL")]
        print(f"{name}: {'caught (' + fails[0][6:110] + ')' if fails else 'NOT CAUGHT'}")
        caught += bool(fails)
print(f"{caught} of {len(M)} mutants caught")
sys.exit(0 if caught == len(M) else 1)
