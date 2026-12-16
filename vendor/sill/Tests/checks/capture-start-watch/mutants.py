"""Mutants of CaptureStartWatch.swift: each changes it in one place, is compiled with the check and must make it
fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillHost/CaptureStartWatch.swift")
MUTANTS = [
    ("a frame at the deadline is shown", "guard now < deadline else { phase = .stalled; return false }",
     "guard now <= deadline else { phase = .stalled; return false }"),
    ("a late frame does not mark the stall", "guard now < deadline else { phase = .stalled; return false }",
     "guard now < deadline else { return false }"),
    ("a stalled start shows frames again", "        case .stalled: return false\n        case .waiting, .running:",
     "        case .stalled: return true\n        case .waiting, .running:"),
    ("a live start stops showing frames", "        case .live: return true", "        case .live: return false"),
    ("an answer at the deadline is not a stall", "phase = now >= deadline ? .stalled : .running", "phase = .running"),
    ("an answer after a frame re-judges the start", "guard phase == .waiting else { return }", ""),
    ("stalled() ignores the limit", "case .waiting, .running: return now >= deadline", "case .waiting, .running: return false"),
    ("a stall does not stay one", "case .stalled: return true\n        case .waiting", "case .stalled: return false\n        case .waiting"),
    ("the deadline is the start", "beganAt + max(0, limit)", "beganAt"),
    ("the default limit is not the rule's", "init(beganAt: TimeInterval, limit: TimeInterval = Self.limit)",
     "init(beganAt: TimeInterval, limit: TimeInterval = 5)"),
]
def compile_check(swift_path, exe):
    return subprocess.run(
        ["swiftc", "-package-name", "SillHost", swift_path, os.path.join(HERE, "main.swift"), "-o", exe],
        capture_output=True, text=True)


def first_line(text):
    lines = text.strip().splitlines()
    return lines[0] if lines else ""


src = open(F).read()
with tempfile.TemporaryDirectory() as base:
    baseline_swift = os.path.join(base, "CaptureStartWatch.swift")
    open(baseline_swift, "w").write(src)
    baseline_exe = os.path.join(base, "check")
    built = compile_check(baseline_swift, baseline_exe)
    if built.returncode != 0:
        print("baseline: failed to compile")
        print(first_line(built.stderr))
        sys.exit(1)
    ran = subprocess.run([baseline_exe], capture_output=True, text=True)
    if ran.returncode != 0:
        print("baseline: failed")
        sys.stdout.write(ran.stdout)
        sys.stdout.write(ran.stderr)
        sys.exit(1)
print("baseline: passed")

run = caught = not_run = 0
for name, old, new in MUTANTS:
    if src.count(old) != 1:
        not_run += 1
        print(f"not run  {name}: pattern found {src.count(old)} times")
        continue
    with tempfile.TemporaryDirectory() as d:
        mutant = os.path.join(d, "CaptureStartWatch.swift")
        open(mutant, "w").write(src.replace(old, new, 1))
        exe = os.path.join(d, "check")
        built = compile_check(mutant, exe)
        if built.returncode != 0:
            not_run += 1
            detail = first_line(built.stderr)
            print(f"not run  {name}: did not compile" + (f": {detail}" if detail else ""))
            continue
        ran = subprocess.run([exe], capture_output=True, text=True)
    run += 1
    if ran.returncode != 0:
        caught += 1
        print(f"caught  {name}")
    else:
        print(f"MISSED  {name}")
print(f"run {run}, caught {caught}, not-run {not_run}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if not_run == 0 and caught == len(MUTANTS) else 1)
