"""Mutate the sampler while retaining real FramePacing and ViewerCredit behavior."""
import os, subprocess, sys, tempfile
ROOT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(ROOT, "Sources/SillHost/MirrorPressure.swift")
P = os.path.join(ROOT, "Sources/SillHost/FramePacing.swift")
M = [
    ("startup treated as recovery", "pacing.recovering", "pacing.needsKeyframe"),
    ("startup window charged", "!startup && (credit.video.count > 0 || waiting)", "(credit.video.count > 0 || waiting)"),
    ("startup treated as healthy", "acknowledgedVideo && !waiting && !startup", "acknowledgedVideo && !waiting"),
    ("legacy startup treated as healthy", "drainedVideo && backlog.frames == 0 && !startup", "drainedVideo && backlog.frames == 0"),
    ("recovery ignored", " || pacing.recovering", ""),
    ("loss ignored", "withheld > withheldAtStart", "false"),
    ("prior loss counted", "withheld > withheldAtStart", "withheld > 0"),
    ("old generation ACK counted", "end > creditFloor", "end > 0"),
    ("non-video ACK counted", "credit.justAcked.map(\\.end).max()", "Optional(credit.acknowledged)"),
    ("oldest end counts", "credit.justAcked.map(\\.end).max()", "credit.justAcked.first?.end"),
    ("last ACK replaces progress", "{ acknowledgedVideo = true }", "{ acknowledgedVideo = true } else { acknowledgedVideo = false }"),
    ("delivery replayed", "            acknowledgedVideo = false", ""),
    ("socket drain counts as ACK", "return acknowledgedVideo &&", "return (acknowledgedVideo || drainedVideo) &&"),
    ("waiting ignored", " && !waiting", ""),
    ("unconfirmed credit treated as behind", "if credit?.confirmed == false { return .idle }", ""),
    ("credit overrun ignored", "if behind ||", "if"),
    ("no keyframe allowance", "credit.advancingKeyframe(now: now)", "false"),
    ("keyframe allowance never expires", "credit.advancingKeyframe(now: now)", "true"),
    ("history replaces congestion", "credit.congestedSeconds > 0", "credit.measuredBitrate != nil"),
    ("congestion latches", "credit.congestedSeconds > 0", "credit.congestedSeconds > 0 || credit.measuredBitrate != nil"),
    ("trial allowance ignored", "allowance: allowance", "allowance: 0"),
    ("stale video ignored", " || credit.staleVideo(now: now, allowance: allowance)", ""),
    ("legacy backlog ignored", "backlog.oldestWait >= FramePacing.homeLate", "false"),
    ("queued legacy video healthy", " && backlog.frames == 0", ""),
    ("empty socket healthy", "drainedVideo && ", ""),
    ("legacy drainage replayed", "            drainedVideo = false", ""),
]
source = open(F).read()
caught = 0
for name, old, new in M:
    if source.count(old) != 1:
        print(f"{name}: NOT APPLIED ({source.count(old)} places)"); continue
    with tempfile.TemporaryDirectory() as t:
        mutant = os.path.join(t, "MirrorPressure.swift"); open(mutant, "w").write(source.replace(old, new))
        exe = os.path.join(t, "check")
        subprocess.run(["swiftc", P, mutant, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if not os.path.exists(exe): print(f"{name}: did not compile"); continue
        out = subprocess.run([exe], capture_output=True, text=True).stdout
        fails = [l for l in out.splitlines() if l.startswith("FAIL")]
        print(f"{name}: {'caught (' + fails[0][5:110] + ')' if fails else 'NOT CAUGHT'}")
        caught += bool(fails)
print(f"{caught} of {len(M)} mutants caught")
sys.exit(0 if caught == len(M) else 1)
