"""Mutants of a scoped share's settings: each changes one place, is compiled (or read) with the
check and must make it fail. The pure ones are compiled files; the coordinator ones are copies of
StreamCoordinator.swift the check reads with --coordinator-mutant. usage: mutants.py ROOT"""
import os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

ROOT = sys.argv[1]
CHECK = "scoped-quality"
H = "Sources/SillHost/"

PURE = [
    ("SQ1 the size applied live", H + "LiveQuality.swift",
     "              next.captureScale == running.captureScale,", "              true,"),
    ("SQ2 the rate applied live", H + "LiveQuality.swift",
     "        guard next.fps == running.fps, next.pipelineFPS == running.pipelineFPS,\n", "        guard true,\n"),
    ("SQ3 the encoder's target not following the rate", "Sources/StreamProtocol/HostSettings.swift",
     "return min(knob * rate / 60, maxEncoderBitrate)", "return min(knob, maxEncoderBitrate)"),
    ("SQ4 the virtual display switch offered in scoped mode", H + "ScopedSettings.swift",
     "        s.virtualDisplayAvailable = false\n", "        s.virtualDisplayAvailable = true\n"),
    ("SQ5 the microphone ungated in scoped mode", H + "ScopedSettings.swift",
     "        if !microphoneGranted { s.microphone = nil }\n", ""),
    ("SQ6 kind 17 permitted to a stranger", H + "ScopedPublication.swift",
     "            guard recipient == client else { return false }\n", ""),
    ("SQ7 an immutable single window takes kind 17", H + "ScopedPublication.swift",
     "            if singleWindowID != nil {\n", "            if false {\n"),
]

COORD = H + "StreamCoordinator.swift"
TEXT = [
    ("SQ8 the scoped virtual display not stripped", "        if scopedWindowMode { incoming.virtualDisplay = nil }\n",
     "        if false { incoming.virtualDisplay = nil }\n"),
    ("SQ9 the stream's mbps not updated", "                publishStreamBitrate(target.bitrate)\n                share.appliedAwayVideoTarget = target\n",
     "                share.appliedAwayVideoTarget = target\n"),
    ("SQ10 the Mirror target at the requested rate", "fps: max(pipelineFPS, 1)", "fps: max(maxFPS, 1)"),
    ("SQ11 the exact window takes a quality change",
     "guard share.publication.singleWindowID == nil else { publishSettings(); return }", "guard true else { publishSettings(); return }"),
    ("SQ12 every scoped change applies the quality", "if moved || speedMoved { applyScopedQuality(speedMoved: speedMoved) }",
     "if true { applyScopedQuality(speedMoved: speedMoved) }"),
    ("SQ13 the scoped pending takes the virtual display", "        applied.virtualDisplay = config.virtualDisplay\n",
     "        applied.virtualDisplay = next.virtualDisplay\n"),
    ("SQ14 select does not consume the scoped pending",
     "if pendingConfig != nil || (awayWanted != awayRunning && flipWait == nil) { applyScopedPending() }", "if false { applyScopedPending() }"),
    ("SQ15 the watch does not keep a bitrate live", "                        encoder.updateBitrate(target.bitrate)\n"
     "                        self.publishStreamBitrate(target.bitrate)\n"
     "                        share.appliedAwayVideoTarget = target\n                        continue\n",
     "                        encoder.updateBitrate(target.bitrate)\n"
     "                        self.publishStreamBitrate(target.bitrate)\n"
     "                        share.appliedAwayVideoTarget = target\n"),
    ("SQ16 the link pinned to this connection's domain",
     "$0.bitrate == t.effective(away: awayWanted).bitrate", "$0.bitrate == t.effective(away: thisAway).bitrate"),
    ("SQ17 paired pinned to true", "sessionPaired: sessionPaired(id)", "sessionPaired: true"),
    ("SQ18 the started stream shows the per-60 knob", "mbps: startingBitrate / 1_000_000", "mbps: bitrate / 1_000_000"),
    ("SQ19 the card shows the per-60 knob", "$0.stream?.mbps = target / 1_000_000",
     "$0.stream?.mbps = bitrate / 1_000_000"),
]

caught = 0
total = 0
not_run = 0
work = tempfile.mkdtemp()
baseline = os.path.join(work, "baseline")
ok, out = module.build(CHECK, ROOT, baseline)
if not ok:
    print(out)
    sys.exit(2)

for index, (name, rel, old, new) in enumerate(PURE):
    total += 1
    src = open(os.path.join(ROOT, rel)).read()
    if src.count(old) != 1:
        not_run += 1
        print(f"{name}: NOT APPLIED (pattern found {src.count(old)} times)")
        continue
    exe = os.path.join(work, f"m{index}")
    ok, out = module.build(CHECK, ROOT, exe, overrides={rel: src.replace(old, new, 1)})
    if not ok:
        not_run += 1
        print(f"{name}: did not compile")
        continue
    r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        caught += 1
        failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
        print(f"{name}: caught ({failed[0][:100] if failed else 'exit status ' + str(r.returncode)})")
    else:
        print(f"{name}: NOT CAUGHT")

coord_src = open(os.path.join(ROOT, COORD)).read()
for index, (name, old, new) in enumerate(TEXT, len(PURE)):
    total += 1
    if coord_src.count(old) != 1:
        not_run += 1
        print(f"{name}: NOT APPLIED (pattern found {coord_src.count(old)} times)")
        continue
    path = os.path.join(work, f"coordinator{index}.swift")
    open(path, "w").write(coord_src.replace(old, new, 1))
    r = subprocess.run([baseline, "--coordinator-mutant", path], capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        caught += 1
        failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
        print(f"{name}: caught ({failed[0][:100] if failed else 'exit status ' + str(r.returncode)})")
    else:
        print(f"{name}: NOT CAUGHT")

print(f"mutants caught: {caught} of {total}")
sys.exit(0 if not_run == 0 and caught == total else 1)
