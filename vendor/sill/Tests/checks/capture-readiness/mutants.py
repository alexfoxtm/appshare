"""Mutants of CaptureReadiness.swift: each changes it in one place, is compiled with the check and must make it
fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillHost/CaptureReadiness.swift")
MUTANTS = [
    ("userDeclined not a refusal", "errorCode == userDeclinedCode { return .refused }", "errorCode == userDeclinedCode { return .failed(code: -3801) }"),
    ("empty content granted", "count > 0 ? .ready(eligibleWindows: 0) : .unavailable(.emptyCatalog)", ".ready(eligibleWindows: 0)"),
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
]
src = open(F).read(); caught = 0
for name, old, new in MUTANTS:
    assert src.count(old) == 1, name
    with tempfile.TemporaryDirectory() as d:
        m = os.path.join(d, "CaptureReadiness.swift"); open(m, "w").write(src.replace(old, new))
        exe = os.path.join(d, "check")
        b = subprocess.run(["swiftc", "-package-name", "SillHost", m, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True)
        failed = b.returncode != 0 or subprocess.run([exe], capture_output=True).returncode != 0
    caught += failed
    print(("caught  " if failed else "MISSED  ") + name)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
