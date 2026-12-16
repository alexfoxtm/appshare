#!/usr/bin/env python3
# Each mutant changes Sources/SillHost/AutoStreamPolicy.swift in one place (in a copy under
# .build/checks/auto-stream-timeline/, never the file itself); the check (main.swift here) must
# fail on every one. Three of them (the settle debt, the re-enabled edge and the re-enabled rate)
# are missed by auto-stream-policy: this timeline catches them.
import subprocess, sys, os
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.abspath(os.path.join(here, '..', '..', '..'))
host = os.path.join(root, 'Sources', 'SillHost')
src = open(os.path.join(host, 'AutoStreamPolicy.swift')).read()
out = os.path.join(root, '.build', 'checks', 'auto-stream-timeline')
mutants = [
    ("idle keeps the long-edge streak", "case .idle:\n                resetStreaks()",
     "case .idle:\n                goodFPS = 0\n                pressured = 0"),
    ("idle spends the settle window", "case .idle:\n                resetStreaks()",
     "case .idle:\n                resetStreaks()\n                if settled > 0 { settled -= 1 }"),
    ("idle renews the settle window", "case .idle:\n                resetStreaks()",
     "case .idle:\n                resetStreaks()\n                settled = max(settled, settleAfterFall)"),
    ("every request drops the settle debt", "if !auto { settled = 0 }", "settled = 0"),
    ("re-enabled edge keeps its level",
     "if caps.autoLongEdge, !wasAutoLongEdge { longEdgeLevel = initialLongEdge }", ""),
    ("re-enabled rate keeps its level",
     "if caps.autoFPS, !wasAutoFPS { fpsLevel = startFPS }", ""),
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
