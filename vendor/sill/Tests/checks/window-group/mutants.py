"""Mutants of WindowGroup.swift (issue #340): each changes it in one place, is compiled with the
check and must make it fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillHost/WindowGroup.swift")
MUTANTS = [
    ("a sheet of another process joins", "ax.role == \"AXSheet\" && ax.pid == shared.pid", "ax.role == \"AXSheet\""),
    ("a row below the pop-up level joins", "guard row.layer >= snapshot.popUpMenuLevel", "guard row.layer > snapshot.popUpMenuLevel"),
    ("an invisible menu joins", "row.alpha > 0, row.onScreen", "row.alpha >= 0, row.onScreen"),
    ("a menu of another process joins", "for row in snapshot.above where row.pid == shared.pid && !isForeignOwner(row)", "for row in snapshot.above where !isForeignOwner(row)"),
    ("the shadow is kept around a menu", "guard let frame = ax?.frame, !frame.isEmpty, bounds.contains(frame) else { return bounds }\n        return frame", "guard let frame = ax?.frame, !frame.isEmpty, bounds.contains(frame) else { return bounds }\n        return bounds"),
    ("a modal that did not become key from W joins", "} else if focused.key, snapshot.wasSharedKey {", "} else if focused.key {"),
    ("the canvas is not clamped to the display", "let clamped = expanded.intersection(display)", "let clamped = expanded"),
    ("the canvas is not rounded", "to step: CGFloat = 16", "to step: CGFloat = 1"),
    ("the canvas does not hold after a menu closes", "static let hold: TimeInterval = 1", "static let hold: TimeInterval = 0"),
    ("a menu of the process is refused", "return ownerMatches && (role == \"AXMenu\" || role == \"AXMenuItem\")", "return ownerMatches && role == \"AXMenu\""),
    ("keys go to a pop-up", "$0.id == focused && ($0.kind == .sheet || $0.kind == .modal)", "$0.id == focused"),
    ("an inactive app still groups", "guard snapshot.appActive else {", "guard true else {"),
    ("a panel service window at another frame joins", "guard sameFrame(row.bounds, frame) else { continue }", ""),
]
caught = 0
for name, old, new in MUTANTS:
    src = open(F).read()
    if src.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {src.count(old)} times)"); continue
    with tempfile.TemporaryDirectory() as t:
        mf = os.path.join(t, "WindowGroup.swift"); open(mf, "w").write(src.replace(old, new, 1))
        exe = os.path.join(t, "c")
        subprocess.run(["swiftc", "-O", mf, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if not os.path.exists(exe):
            print(f"{name}: did not compile (caught)"); caught += 1; continue
        try:
            r = subprocess.run([exe], capture_output=True, text=True, timeout=60)
            code, out = r.returncode, r.stdout
        except subprocess.TimeoutExpired:
            code, out = -1, "FAIL timed out"
        if code != 0:
            caught += 1
            failed = [l for l in out.splitlines() if l.startswith("FAIL")]
            print(f"{name}: caught ({failed[0][:90] if failed else f'exit {code}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
