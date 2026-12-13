"""Mutants of EdgeHoldSwitch.swift. Each changes it in one place and must make the check fail."""
import os, subprocess, sys
SP = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(SP, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", "edge-hold-switch")
os.makedirs(OUT, exist_ok=True)
SRC = os.path.join(ROOT, "iOSClient/EdgeHoldSwitch.swift")
orig = open(SRC).read()
MUTANTS = [
    ("B1 no band", "static let band: CGFloat = 36", "static let band: CGFloat = 0"),
    ("B2 the left edge exclusive", "if point.x <= band { return .left }", "if point.x < band { return .left }"),
    ("B3 the right edge exclusive", "if stage.width - point.x <= band { return .right }", "if stage.width - point.x < band { return .right }"),
    ("N1 left steps forward", "let next = side == .left ? index - 1 : index + 1", "let next = side == .left ? index + 1 : index + 1"),
    ("N2 right steps back", "let next = side == .left ? index - 1 : index + 1", "let next = side == .left ? index - 1 : index - 1"),
    ("N3 the ends wrap",
     "let next = side == .left ? index - 1 : index + 1\n        guard ids.indices.contains(next) else { return nil }",
     "let next = side == .left ? (index + ids.count - 1) % ids.count : (index + 1) % ids.count\n        guard ids.indices.contains(next) else { return nil }"),
    ("D1 the lift clicks", "return Decision(switchTo: id, clickOnRelease: false)", "return Decision(switchTo: id, clickOnRelease: true)"),
    ("D2 window mode ignored", "guard context.windowMode, let selected = context.selected,", "guard true, let selected = context.selected,"),
    ("F1 the lift still clicks", "guard swallowTap else { return true }", "guard false else { return true }"),
    ("F2 an edge hold still pans", "var blocksPan: Bool { holdingEdge }", "var blocksPan: Bool { false }"),
    ("F3 an older lift clears the new hold", "guard seen == generation else { return }", "guard true else { return }"),
]
caught = 0
for name, old, new in MUTANTS:
    if orig.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {orig.count(old)} times)"); continue
    src = os.path.join(OUT, "EdgeHoldSwitch.swift")
    open(src, "w").write(orig.replace(old, new, 1))
    exe = os.path.join(OUT, "mutant")
    if os.path.exists(exe): os.remove(exe)
    c = subprocess.run(["swiftc", "-O", src, os.path.join(SP, "main.swift"), "-o", exe], capture_output=True, text=True)
    if c.returncode != 0:
        print(f"{name}: did not compile: {c.stderr.strip().splitlines()[0] if c.stderr.strip() else ''}"); continue
    r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
    failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
    if r.returncode != 0:
        caught += 1
        print(f"{name}: caught ({len(failed)} FAIL lines; first: {failed[0][:150] if failed else 'exit ' + str(r.returncode)})")
    else:
        print(f"{name}: SURVIVED")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
