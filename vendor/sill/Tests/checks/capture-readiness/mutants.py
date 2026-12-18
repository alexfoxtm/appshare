"""Mutants of CaptureReadiness.swift and StatusPanelReadiness.swift: each changes one file in one place,
is compiled with the check and must make it fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
CAPTURE = os.path.join(WT, "Sources/SillHost/CaptureReadiness.swift")
PANEL = os.path.join(WT, "Sources/SillMenuBar/StatusPanelReadiness.swift")
MUTANTS = [
    ("userDeclined not a refusal", "capture", "errorCode == userDeclinedCode { return .refused }", "errorCode == userDeclinedCode { return .failed(code: -3801) }"),
    ("empty content granted", "capture", "count > 0 ? .ready(eligibleWindows: nil) : .unavailable(.emptyCatalog)", ".ready(eligibleWindows: nil)"),
    ("uncounted ready counted as zero", "capture", "count > 0 ? .ready(eligibleWindows: nil) : .unavailable(.emptyCatalog)", "count > 0 ? .ready(eligibleWindows: 0) : .unavailable(.emptyCatalog)"),
    ("stale grant admits", "capture", "now - at <= Self.lifetime", "true"),
    ("a clock that went back is fresh", "capture", "now - at >= 0 && ", ""),
    ("refusal does not win over preflight", "capture", "if verdict == .denied && fresh(now) { return false }", ""),
    ("preflight true→false not revoked", "capture", "            invalidate()\n            return .revoked\n", "            return .notAllowed\n"),
    ("late probe accepted", "capture", "guard token == epoch else { return false }", ""),
    ("background timeout overwrites a ready", "capture", "if explicit || !(verdict.accessGranted && fresh(now)) {", "if true {"),
    ("invalidate keeps the verdict", "capture", "        epoch &+= 1\n        inFlight = nil\n        verdict = .unchecked\n", "        epoch &+= 1\n        inFlight = nil\n"),
    ("stream refusal keeps old probes", "capture", "    package mutating func recordRefusal(now: TimeInterval) {\n        epoch &+= 1\n", "    package mutating func recordRefusal(now: TimeInterval) {\n"),
    ("reverify too soon", "capture", "now - at >= Self.reverifyAfter", "true"),
    ("reverify while preflight true", "capture", "guard !preflight, inFlight == nil,", "guard inFlight == nil,"),
    ("late eligible count applied", "capture", "guard token == epoch, verdict.accessGranted else { return }", "guard verdict.accessGranted else { return }"),
    ("stale ready not kept for display", "capture", "return preflight && verdict.accessGranted ? verdict : .unchecked", "return .unchecked"),
    ("stale refusal shown with a grant", "capture", "preflight && verdict.accessGranted", "preflight"),
    ("uncounted ready shown as no windows", "panel", "case .ready(.some(0)): self = .noWindows", "case .ready: self = .noWindows"),
    ("counted zero not shown as no windows", "panel", "case .ready(.some(0)): self = .noWindows", "case .ready(.some(0)): self = .ready"),
]


def compile_check(capture_path, panel_path, exe):
    return subprocess.run(
        ["swiftc", "-package-name", "SillHost", capture_path, panel_path, os.path.join(HERE, "main.swift"), "-o", exe],
        capture_output=True, text=True)


def first_line(text):
    lines = text.strip().splitlines()
    return lines[0] if lines else ""


sources = {"capture": open(CAPTURE).read(), "panel": open(PANEL).read()}
with tempfile.TemporaryDirectory() as base:
    baseline = {}
    for key, path in (("capture", CAPTURE), ("panel", PANEL)):
        baseline[key] = path
    baseline_exe = os.path.join(base, "check")
    built = compile_check(baseline["capture"], baseline["panel"], baseline_exe)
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
for name, which, old, new in MUTANTS:
    src = sources[which]
    if src.count(old) != 1:
        not_run += 1
        print(f"not run  {name}: pattern found {src.count(old)} times")
        continue
    with tempfile.TemporaryDirectory() as d:
        mutant = os.path.join(d, "CaptureReadiness.swift" if which == "capture" else "StatusPanelReadiness.swift")
        open(mutant, "w").write(src.replace(old, new, 1))
        capture_path, panel_path = (mutant, PANEL) if which == "capture" else (CAPTURE, mutant)
        exe = os.path.join(d, "check")
        built = compile_check(capture_path, panel_path, exe)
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
