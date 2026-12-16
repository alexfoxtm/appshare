#!/usr/bin/env python3
# Each mutant changes Sources/SillHost/AutoStreamPolicy.swift in one place (in a copy under
# .build/checks/auto-stream-policy/, never the file itself); the check (main.swift here) must fail on every one.
import subprocess, sys, os
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, '..', '..', '..'))
host = os.path.join(root, 'Sources', 'SillHost')
src = open(os.path.join(host, 'AutoStreamPolicy.swift')).read()
out = os.path.join(root, '.build', 'checks', 'auto-stream-policy')
mutants = [
    ("idle preserving stale streaks", "case .idle:\n                resetDwell()", "case .idle:"),
    ("idle clearing pressure", "case .idle:\n                resetDwell()", "case .idle:\n                resetDwell()\n                pressured = 0"),
    ("a request clearing pressure", "            resetDwell()\n            if !auto { settled = 0 }", "            resetDwell()\n            pressured = 0\n            if !auto { settled = 0 }"),
    ("pressure surviving health", "case .healthy:\n                pressured = 0", "case .healthy:"),
    ("manual retaining old pressure", "if !auto { settled = 0 }", ""),
    ("Auto opens at the raised edge", "static let initialLongEdge = 1280", "static let initialLongEdge = 1920"),
    ("a fall after two bad seconds", "static let fallAfter = 3", "static let fallAfter = 2"),
    ("no settle window", "static let settleAfterFall = 20", "static let settleAfterFall = 0"),
    ("the rate raises one second early", "static let raiseFPSAfter = 8", "static let raiseFPSAfter = 7"),
    ("the edge raises one second early", "static let raiseLongEdgeAfter = 20", "static let raiseLongEdgeAfter = 19"),
    ("a legacy viewer treated as Auto", "caps.autoFPS = autoFPS == true", "caps.autoFPS = autoFPS != false"),
    ("the edge capped at home too", "? (remote ? longEdgeLevel : nil)", "? longEdgeLevel"),
    ("Auto passing the viewer's own rate", "min(fpsLevel, requestedFPS)", "fpsLevel"),
    ("pressure not renewing the quiet window", "                settled = max(settled, settleAfterFall)\n", ""),
    ("the rate ladder skipping 30", "fpsLevel = fpsLevel < startFPS ? startFPS : healthyFPS", "fpsLevel = healthyFPS"),
    ("an explicit edge following pressure", ": explicitLongEdge", ": longEdgeLevel"),
]
caught = 0; ok = True
for i, (name, old, new) in enumerate(mutants, 1):
    if src.count(old) != 1:
        print(f"M{i:02} BAD      {name}: the text to change is found {src.count(old)} times"); ok = False; continue
    d = os.path.join(out, f"m{i:02}"); os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "AutoStreamPolicy.swift"), "w").write(src.replace(old, new))
    b = subprocess.run(["swiftc", "-O", os.path.join(host, "FramePacing.swift"), os.path.join(host, "MirrorPressure.swift"),
                        os.path.join(d, "AutoStreamPolicy.swift"), os.path.join(here, "main.swift"), "-o", os.path.join(d, "check")],
                       capture_output=True, text=True)
    if b.returncode != 0:
        print(f"M{i:02} NOBUILD  {name}"); ok = False; continue
    r = subprocess.run([os.path.join(d, "check")], capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        caught += 1; print(f"M{i:02} CAUGHT   {name}")
    else:
        ok = False; print(f"M{i:02} MISSED   {name}")
print(f"{caught} of {len(mutants)} mutants caught")
sys.exit(0 if ok and caught == len(mutants) else 1)
