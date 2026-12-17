"""Mutants of a Mirror viewer's limits: each changes one place, is compiled (the pure file) or
read (the encoder, server and coordinator) with the check, and must make it fail.
usage: mutants.py ROOT"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

ROOT = sys.argv[1]
CHECK = "mirror-stream-limits"
H = "Sources/SillHost/"

PURE = [
    ("ML1 no limit ever applied", H + "MirrorStreamLimits.swift",
     "guard limit < edge else { return value }", "guard limit < 0 else { return value }"),
    ("ML1b an uncapped source rounded", H + "MirrorStreamLimits.swift",
     "guard limit < edge else { return value }", "guard limit <= edge else { return value }"),
    ("ML2 a capped side kept odd", H + "MirrorStreamLimits.swift",
     "(value * limit / edge) & ~1", "value * limit / edge"),
    ("ML3 a capped side reaching 1", H + "MirrorStreamLimits.swift",
     "return max(2, ", "return max(1, "),
    ("ML4 the rate from the source's pixels", H + "MirrorStreamLimits.swift",
     "pixels: w * h", "pixels: width * height"),
    ("ML5 the viewer's rate ignored", H + "MirrorStreamLimits.swift",
     "let rate = fps > 0 ?", "let rate = fps > 1_000 ?"),
    ("ML6 the StreamRate ladder skipped", H + "MirrorStreamLimits.swift",
     "StreamRate.capped(fps, pixels: w * h, software: software)", "fps"),
    ("ML7 the share ignoring the rate", H + "MirrorStreamLimits.swift",
     "* Double(rate) / Double(baseFPS)", "* 1"),
    ("ML8 the share ignoring the pixels", H + "MirrorStreamLimits.swift",
     "Double(w * h) / Double(width * height)", "1"),
    ("ML9 the software encoder on the hardware budget", H + "MirrorStreamLimits.swift",
     "software: software)", "software: false)"),
]

# arg, file, old, new: the compiled check reads a mutated copy through its argument.
TEXT = [
    ("--encoder-mutant", "ML10 the cadence at the requested rate", H + "HEVCEncoder.swift",
     "let interval = 1 / Double(activeOutput.fps)", "let interval = 1 / Double(requestedOutput.fps)"),
    ("--encoder-mutant", "ML11 the request made active at once", H + "HEVCEncoder.swift",
     "activeOutput = requestedOutput", "activeOutput = activeOutput"),
    ("--encoder-mutant", "ML12 the session at the source's size", H + "HEVCEncoder.swift",
     "HEVCEncoder.makeSession(width: output.width, height: output.height, fps: output.fps",
     "HEVCEncoder.makeSession(width: width, height: height, fps: output.fps"),
    ("--encoder-mutant", "ML13 the request not stored", H + "HEVCEncoder.swift",
     "self.requestedOutput = output", "self.activeOutput = output"),
    ("--coordinator-mutant", "ML14 no ceiling on the request", H + "StreamCoordinator.swift",
     "let rate = min(requested, self.mirrorCaptureCeiling)", "let rate = requested"),
    ("--server-mutant", "ML15 the edge dropped", H + "StreamServer.swift",
     "onMirrorLimits?(client.connection, generation, viewport.maxStreamLongEdge, fps)",
     "onMirrorLimits?(client.connection, generation, nil, fps)"),
    ("--server-mutant", "ML16 any edge taken", H + "StreamServer.swift",
     "![1280, 1920, 2560, 3840].contains(edge)", "edge < 0"),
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

for arg, name, rel, old, new in TEXT:
    total += 1
    src = open(os.path.join(ROOT, rel)).read()
    if src.count(old) != 1:
        not_run += 1
        print(f"{name}: NOT APPLIED (pattern found {src.count(old)} times)")
        continue
    path = os.path.join(work, f"{os.path.basename(rel)}.mutant")
    open(path, "w").write(src.replace(old, new, 1))
    r = subprocess.run([baseline, arg, path], capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        caught += 1
        failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
        print(f"{name}: caught ({failed[0][:100] if failed else 'exit status ' + str(r.returncode)})")
    else:
        print(f"{name}: NOT CAUGHT")

print(f"mutants caught: {caught} of {total}")
sys.exit(0 if not_run == 0 and caught == total else 1)
