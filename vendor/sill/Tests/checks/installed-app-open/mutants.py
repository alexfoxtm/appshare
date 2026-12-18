"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/installed-app-open/mutants/, never the file itself); the installed-app-open
check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "installed-app-open"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

SOURCE = "Sources/SillHost/InstalledAppOpen.swift"

MUTANTS = [
    # Which app is opened.
    ("an already running app is opened again", SOURCE,
     "        if opener.isRunning(bundleID) { return .alreadyOpen }\n", ""),
    ("the open activates the app", SOURCE,
     "configuration.activates = false", "configuration.activates = true"),
    ("the open starts a new instance", SOURCE,
     "configuration.createsNewApplicationInstance = false",
     "configuration.createsNewApplicationInstance = true"),
    ("the open allows substitution", SOURCE,
     "configuration.allowsRunningApplicationSubstitution = false",
     "configuration.allowsRunningApplicationSubstitution = true"),

    # What a press reports.
    ("a launch error is not reported", SOURCE,
     "        if let error = await opener.launch(url, configuration) {\n"
     "            return .failed(error.localizedDescription)\n"
     "        }\n",
     "        _ = await opener.launch(url, configuration)\n"),
    ("an opened app is reported as already open", SOURCE,
     "        return .opened\n", "        return .alreadyOpen\n"),
]

caught = 0
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    exe = os.path.join(folder, "check")
    ok, log = module.build(CHECK, ROOT, exe, {rel: source.replace(old, new)})
    if not ok:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    code, out = module.run(exe)
    failed = [line[5:] for line in out.splitlines() if line.startswith("FAIL")]
    hit = code != 0
    caught += hit
    crash = f" (crashed: exit {code})" if code < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
