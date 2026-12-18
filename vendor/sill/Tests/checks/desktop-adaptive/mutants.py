"""Each mutant of DesktopAdaptive.swift changes one behavior in its own copy of the sources
(under .build/checks/desktop-adaptive/mutants/, never the file itself); the desktop-adaptive
check (main.swift here) must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
ADAPTIVE = "Sources/SillHost/DesktopAdaptive.swift"
GATE = "Sources/SillHost/AdaptiveFrameGate.swift"
OUT = os.path.join(ROOT, ".build", "checks", "desktop-adaptive", "mutants")

MUTANTS = [
    # The rate and the viewer ceiling.
    ("the low rate is not held to the stream floor",
     ADAPTIVE,
     "static func rate(_ fps: Int?) -> Int { min(120, max(24, fps ?? 60)) }",
     "static func rate(_ fps: Int?) -> Int { min(120, max(0, fps ?? 60)) }"),
    ("a rate above the stream ceiling is kept",
     ADAPTIVE,
     "static func rate(_ fps: Int?) -> Int { min(120, max(24, fps ?? 60)) }",
     "static func rate(_ fps: Int?) -> Int { max(24, fps ?? 60) }"),
    ("a client that did not say runs at 24",
     ADAPTIVE,
     "static func rate(_ fps: Int?) -> Int { min(120, max(24, fps ?? 60)) }",
     "static func rate(_ fps: Int?) -> Int { min(120, max(24, fps ?? 24)) }"),
    ("the fastest viewer sets the ceiling",
     ADAPTIVE,
     "rates.map(rate).min()",
     "rates.map(rate).max()"),
    ("the viewer rates skip the stream's clamp",
     ADAPTIVE,
     "rates.map(rate).min()",
     "rates.min()"),

    # The toggle and the gate steps.
    ("turning the gate on flushes too",
     ADAPTIVE,
     "(wasEnabled ? [.flushPending] : [])",
     "(enabled ? [.flushPending] : [])"),
    ("the gate is reset to the old ceiling",
     ADAPTIVE,
     "+ [.reset(enabled: enabled, ceiling: ceiling, fullCadence: fullCadence)]",
     "+ [.reset(enabled: enabled, ceiling: wasCeiling, fullCadence: fullCadence)]"),
    ("the reset keeps the old enabled state",
     ADAPTIVE,
     ".reset(enabled: enabled, ceiling: ceiling, fullCadence: fullCadence)",
     ".reset(enabled: wasEnabled, ceiling: ceiling, fullCadence: fullCadence)"),
    ("an unchanged setting still resets the gate",
     ADAPTIVE,
     "guard enabled == wasEnabled else {",
     "guard enabled != wasEnabled else {"),
    ("a ceiling change is ignored",
     ADAPTIVE,
     "if ceiling != wasCeiling { steps.append(.ceiling(ceiling)) }",
     "if ceiling == wasCeiling { steps.append(.ceiling(ceiling)) }"),
    ("the ceiling step carries the old ceiling",
     ADAPTIVE,
     "steps.append(.ceiling(ceiling))",
     "steps.append(.ceiling(wasCeiling))"),
    ("a full-cadence change is ignored",
     ADAPTIVE,
     "if fullCadence != wasFullCadence { steps.append(.fullCadence(fullCadence)) }",
     ""),
    ("the reset forgets full cadence",
     ADAPTIVE,
     ".reset(enabled: enabled, ceiling: ceiling, fullCadence: fullCadence)",
     ".reset(enabled: enabled, ceiling: ceiling, fullCadence: wasFullCadence)"),

    # The start's re-application.
    ("the placeholder gets a re-application",
     ADAPTIVE,
     "guard !placeholder, let scope, scope == live else { return nil }",
     "guard let scope, scope == live else { return nil }"),
    ("a stale epoch is re-applied",
     ADAPTIVE,
     "guard !placeholder, let scope, scope == live else { return nil }",
     "guard !placeholder, let scope else { return nil }"),
    ("the re-application ignores the viewport's rate",
     ADAPTIVE,
     "Reapply(scope: scope, plan: Plan(enabled: enabled, viewerFPS: viewerFPS))",
     "Reapply(scope: scope, plan: Plan(enabled: enabled, viewerFPS: nil))"),

    # What the menu publishes and what a start attaches.
    ("the menu prefers the start's snapshot",
     ADAPTIVE,
     "static func published(started: Plan?, applied: Plan?) -> Plan? { applied ?? started }",
     "static func published(started: Plan?, applied: Plan?) -> Plan? { started ?? applied }"),
    ("the test pattern attaches a gate",
     ADAPTIVE,
     "guard !synthetic, hasFilter else { return nil }",
     "guard hasFilter else { return nil }"),
    ("a start with no filter attaches a gate",
     ADAPTIVE,
     "guard !synthetic, hasFilter else { return nil }",
     "guard !synthetic else { return nil }"),
]

sources = {path: open(os.path.join(ROOT, path)).read() for path in (ADAPTIVE, GATE)}
shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, path, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = sources[path]
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times")
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(folder, exist_ok=True)
    for rel in (ADAPTIVE, GATE):
        text = sources[rel]
        if rel == path:
            text = text.replace(old, new)
        open(os.path.join(folder, os.path.basename(rel)), "w").write(text)
    shutil.copy(os.path.join(HERE, "main.swift"), os.path.join(folder, "main.swift"))
    build = subprocess.run(
        ["swiftc", "-O", os.path.join(folder, "DesktopAdaptive.swift"),
         os.path.join(folder, "AdaptiveFrameGate.swift"),
         os.path.join(folder, "main.swift"), "-o", os.path.join(folder, "check")],
        capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()[0] if build.stderr.strip() else ""
        print(f"DOES NOT COMPILE {label}: {first}")
        continue
    try:
        run = subprocess.run([os.path.join(folder, "check")], capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out")
        continue
    failures = [line for line in run.stdout.splitlines() if line.startswith("FAIL")]
    if run.returncode != 0:
        caught += 1
        first = failures[0][6:116] if failures else "no FAIL line"
        print(f"caught {label}: {len(failures)} failing, e.g. {first}")
    else:
        print(f"MISSED {label}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
