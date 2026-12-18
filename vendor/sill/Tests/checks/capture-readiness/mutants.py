"""Mutants of CaptureReadiness.swift: each changes it in one place, is compiled with the check and must make it
fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillHost/CaptureReadiness.swift")
MUTANTS = [
    ("userDeclined not a refusal", "errorCode == userDeclinedCode { return .refused }", "errorCode == userDeclinedCode { return .failed(code: -3801) }"),
    ("empty content granted", "count > 0 ? .ready(eligibleWindows: nil) : .unavailable(.emptyCatalog)", ".ready(eligibleWindows: nil)"),
    ("an uncounted ready reads as no windows", "case .ready(.some(0)): return \"No windows to share\"", "case .ready: return \"No windows to share\""),
    ("stale grant admits", "now - at <= Self.lifetime", "true"),
    ("a clock that went back is fresh", "now - at >= 0 && ", ""),
    ("refusal does not win over preflight", "if verdict == .denied && fresh(now) { return false }", ""),
    ("preflight true→false not revoked", "            invalidate()\n            return .revoked\n", "            return .notAllowed\n"),
    ("late probe accepted", "guard token == epoch else { return false }", ""),
    ("background timeout overwrites a ready", "if explicit || !(verdict.accessGranted && fresh(now)) {", "if true {"),
    ("invalidate keeps the verdict", "        epoch &+= 1\n        inFlight = nil\n        verdict = .unchecked\n", "        epoch &+= 1\n        inFlight = nil\n"),
    ("stream refusal keeps old probes", "    package mutating func recordRefusal(now: TimeInterval) {\n        epoch &+= 1\n", "    package mutating func recordRefusal(now: TimeInterval) {\n"),
    ("reverify too soon", "now - at >= Self.reverifyAfter", "true"),
    ("reverify while preflight true", "guard !preflight, inFlight == nil,", "guard inFlight == nil,"),
    ("late eligible count applied", "guard token == epoch, verdict.accessGranted else { return }", "guard verdict.accessGranted else { return }"),
    ("stale ready not kept for display", "return preflight && verdict.accessGranted ? verdict : .unchecked", "return .unchecked"),
    ("stale refusal shown with a grant", "preflight && verdict.accessGranted", "preflight"),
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
    baseline_swift = os.path.join(base, "CaptureReadiness.swift")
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
        mutant = os.path.join(d, "CaptureReadiness.swift")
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
