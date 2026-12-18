"""Mutants of StreamScreen.swift's landscape bar region (issue #132): each changes one line and must
make the check (main.swift) fail. usage: mutants.py"""
import os, subprocess, sys
SP = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(SP, "..", "..", ".."))   # the repository
OUT = os.path.join(ROOT, ".build", "checks", "landscape-bar")
os.makedirs(OUT, exist_ok=True)
SRC = os.path.join(ROOT, "iOSClient/StreamScreen.swift")
orig = open(SRC).read()
MUTANTS = {
    "A1 the bar's label blanked": ('case .bar: "Toolbar"', 'case .bar: ""'),
    "A2 the bar's label changed": ('case .bar: "Toolbar"', 'case .bar: "Stream bar"'),
    "A3 the landscape bar unlabeled": (
        "                    .regionLabel(StreamScreen.Region.bar.label)\n                    .transition(chromeTransition)",
        "                    .transition(chromeTransition)"),
}
check = os.path.join(OUT, "check")
b = subprocess.run(["swiftc", "-O", os.path.join(SP, "main.swift"), "-o", check], capture_output=True, text=True)
if b.returncode != 0:
    print(f"the check does not compile\n{b.stderr[:600]}"); sys.exit(1)
caught = 0
for name, (old, new) in MUTANTS.items():
    if orig.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {orig.count(old)} times)"); continue
    path = os.path.join(OUT, "mutant-StreamScreen.swift")
    open(path, "w").write(orig.replace(old, new))
    r = subprocess.run([check, path], capture_output=True, text=True, timeout=300)
    failed = [l[5:] for l in r.stdout.splitlines() if l.startswith("FAIL")]
    ok = r.returncode != 0
    caught += ok
    print(f"{'caught' if ok else 'MISSED'} {name}: {len(failed)} failing, e.g. {[f[:100] for f in failed[:2]]}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
