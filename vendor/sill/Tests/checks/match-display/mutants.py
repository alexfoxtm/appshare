"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/match-display/mutants/, never the file itself); the match-display check must
fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "match-display"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

SWITCHER = "Sources/StreamProtocol/Switcher.swift"
COMPATIBILITY = "Sources/StreamProtocol/Compatibility.swift"
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"

MUTANTS = [
    # What the display chooser offers.
    ("Match is offered without mirror-control consent", SWITCHER,
     "        guard mirrorControlConsent, current != ViewerModeRequest.matchingDisplay,",
     "        guard current != ViewerModeRequest.matchingDisplay,"),
    ("Match is offered for the current Match display", SWITCHER,
     "        guard mirrorControlConsent, current != ViewerModeRequest.matchingDisplay,",
     "        guard mirrorControlConsent, current == ViewerModeRequest.matchingDisplay,"),
    ("Match is offered at the 32-display limit", SWITCHER,
     "              displays.count < ViewerMirrorState.maxDisplays,",
     "              displays.count <= ViewerMirrorState.maxDisplays,"),
    ("Match is added to a list that already has it", SWITCHER,
     "              !displays.contains(where: { $0.id == ViewerModeRequest.matchingDisplay }),",
     "              true,"),
    ("Match is offered without host admission", SWITCHER,
     "              canMatch() else { return displays }",
     "              true else { return displays }"),
    ("Match is placed before the physical displays", SWITCHER,
     "        return displays + [.init(id: ViewerModeRequest.matchingDisplay, name: name,\n"
     "                                 role: ViewerMirrorState.Display.virtualRole)]",
     "        return [.init(id: ViewerModeRequest.matchingDisplay, name: name,\n"
     "                      role: ViewerMirrorState.Display.virtualRole)] + displays"),
    ("Match is named differently", SWITCHER,
     '    public static let name = "Match this device"',
     '    public static let name = "Match"'),
    ("Match is not a virtual display", SWITCHER,
     "                                 role: ViewerMirrorState.Display.virtualRole)]",
     "                                 role: nil)]"),

    # Which Hello counts as the exact marked Home Hello.
    ("singleWindow 2 does not qualify as the version 2 Hello", COMPATIBILITY,
     "    public var isExactMirrorControlHomeV2: Bool { exactMirrorControlHome(singleWindow: 2) }",
     "    public var isExactMirrorControlHomeV2: Bool { exactMirrorControlHome(singleWindow: 1) }"),
    ("singleWindow 1 does not qualify as the version 1 Hello", COMPATIBILITY,
     "    public var isExactMirrorControlHome: Bool { exactMirrorControlHome(singleWindow: 1) }",
     "    public var isExactMirrorControlHome: Bool { exactMirrorControlHome(singleWindow: 2) }"),

    # What the Hello judge accepts.
    ("a marked Hello with an extra key passes the judge", COMPATIBILITY,
     "            guard entries.count == keys.count, Set(entries.map { $0.key }) == keys else { return .invalid }",
     "            guard Set(entries.map { $0.key }).isSuperset(of: keys) else { return .invalid }"),
    ("a marked Hello with an unknown singleWindow marker passes the judge", COMPATIBILITY,
     '                  isInteger(values["singleWindow"], 1) || isInteger(values["singleWindow"], 2),',
     '                  values["singleWindow"] != nil,'),
    ("the dedicated Terminal Hello is not valid", COMPATIBILITY,
     "        return .valid",
     "        return .absent"),

    # What the coordinator does with a Match request.
    ("the picker ignores the negotiated session flag", COORDINATOR,
     "                                                   mirrorControlConsent: session.mirrorControlConsent,",
     "                                                   mirrorControlConsent: true,"),
    ("a fresh Match skips the marked-session rejection", COORDINATOR,
     "           matchingDisplays[id] == nil,\n"
     "           (request.w == nil || request.h == nil || !session.mirrorControlConsent || !mayMatchDisplay(id)) {",
     "           matchingDisplays[id] != nil,\n"
     "           (request.w == nil || request.h == nil || !session.mirrorControlConsent || !mayMatchDisplay(id)) {"),
    ("creation does not recheck the current session", COORDINATOR,
     "            guard let w = request.w, let h = request.h, viewerModes[id]?.mirrorControlConsent == true, mayMatchDisplay(id),",
     "            guard let w = request.w, let h = request.h, mayMatchDisplay(id),"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


caught = 0
base = None
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    mutated = source.replace(old, new)
    if rel == COORDINATOR:
        # The coordinator is read as source by the check, not compiled into it: run the same check
        # in a folder holding the one changed copy.
        if base is None:
            base = os.path.join(OUT, "base", "check")
            os.makedirs(os.path.dirname(base), exist_ok=True)
            ok, log = module.build(CHECK, ROOT, base)
            if not ok:
                raise SystemExit(f"the unmutated check does not compile: {log[:400]}")
        target = os.path.join(folder, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        open(target, "w").write(mutated)
        status, output = run_in(base, folder)
    else:
        exe = os.path.join(folder, "check")
        ok, log = module.build(CHECK, ROOT, exe, {rel: mutated})
        if not ok:
            print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
            continue
        status, output = module.run(exe)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
