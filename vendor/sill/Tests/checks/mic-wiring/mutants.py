"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/mic-wiring/mutants/, never the file itself); the mic-wiring check must fail on
every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "mic-wiring"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

READERS = "Sources/SillHost/MicrophoneReaders.swift"
HAL = "Sources/SillHost/HALMicrophoneOutput.swift"

MUTANTS = [
    # Which readers the feed writer and a granted app admit.
    ("the feed writer is allowed to read", READERS,
     "        let readers = readers.filter { $0.pid > 0 && $0.pid != writer }\n",
     "        let readers = readers.filter { $0.pid > 0 }\n"),
    ("a pid of zero is allowed to read", READERS,
     "        let readers = readers.filter { $0.pid > 0 && $0.pid != writer }\n",
     "        let readers = readers.filter { $0.pid != writer }\n"),
    ("nothing bound allows every reader", READERS,
     "        case .none:\n            return []\n",
     "        case .none:\n            return Array(Set(readers.map(\\.pid))).sorted()\n"),
    ("another process is admitted for the granted app", READERS,
     "            return Array(Set(readers.filter { belongs($0.pid, to: app, facts: facts) }.map(\\.pid))).sorted()\n",
     "            return Array(Set(readers.map(\\.pid))).sorted()\n"),
    ("the granted app itself is refused", READERS,
     "            return Array(Set(readers.filter { belongs($0.pid, to: app, facts: facts) }.map(\\.pid))).sorted()\n",
     "            return []\n"),

    # What the phone's trust gate decides.
    ("an unpaired key may arm", READERS,
     "        guard paired else { return .notPaired }\n",
     "        guard paired else { return .arm }\n"),
    ("no saved grant arms the session", READERS,
     "        return grant == true ? .arm : .needsTrust\n",
     "        return .arm\n"),
    ("a nil grant arms the session", READERS,
     "        return grant == true ? .arm : .needsTrust\n",
     "        return grant == false ? .needsTrust : .arm\n"),
    ("a saved grant needs trust", READERS,
     "        return grant == true ? .arm : .needsTrust\n",
     "        return .needsTrust\n"),

    # What the two owners share.
    ("the armed button does not win the binding", READERS,
     "    var binding: MicrophoneReaders.Binding { sessionArmed ? .anyReader : shareBinding }\n",
     "    var binding: MicrophoneReaders.Binding { shareBinding }\n"),
    ("the route drops the share's hold", READERS,
     "    var routeHeld: Bool { shareRoute || sessionArmed }\n",
     "    var routeHeld: Bool { sessionArmed }\n"),
    ("the route drops the button's hold", READERS,
     "    var routeHeld: Bool { shareRoute || sessionArmed }\n",
     "    var routeHeld: Bool { shareRoute }\n"),
    ("the route needs both owners", READERS,
     "    var routeHeld: Bool { shareRoute || sessionArmed }\n",
     "    var routeHeld: Bool { shareRoute && sessionArmed }\n"),
    ("a share change turns the button off", READERS,
     "    mutating func bindShare(_ binding: MicrophoneReaders.Binding) { shareBinding = binding }\n",
     "    mutating func bindShare(_ binding: MicrophoneReaders.Binding) { shareBinding = binding; sessionArmed = false }\n"),
    ("a share change is ignored", READERS,
     "    mutating func bindShare(_ binding: MicrophoneReaders.Binding) { shareBinding = binding }\n",
     "    mutating func bindShare(_ binding: MicrophoneReaders.Binding) { }\n"),

    # What each owner does to the route.
    ("the share begins the route twice", READERS,
     "        let wasHeld = routeHeld\n"
     "        shareRoute = true\n"
     "        return !wasHeld\n",
     "        let wasHeld = routeHeld\n"
     "        shareRoute = true\n"
     "        return true\n"),
    ("the share does not take its route owner", READERS,
     "        let wasHeld = routeHeld\n"
     "        shareRoute = true\n"
     "        return !wasHeld\n",
     "        let wasHeld = routeHeld\n"
     "        return !wasHeld\n"),
    ("the share ends the route under the button", READERS,
     "        shareRoute = false\n"
     "        return !routeHeld\n",
     "        shareRoute = false\n"
     "        return true\n"),
    ("the share keeps its route owner", READERS,
     "        shareRoute = false\n"
     "        return !routeHeld\n",
     "        return !routeHeld\n"),
    ("arming begins the route under the share", READERS,
     "        let wasHeld = routeHeld\n"
     "        sessionArmed = true\n"
     "        return !wasHeld\n",
     "        let wasHeld = routeHeld\n"
     "        sessionArmed = true\n"
     "        return true\n"),
    ("arming does not hold the route", READERS,
     "        let wasHeld = routeHeld\n"
     "        sessionArmed = true\n"
     "        return !wasHeld\n",
     "        let wasHeld = routeHeld\n"
     "        return !wasHeld\n"),
    ("disarming ends the route under the share", READERS,
     "        sessionArmed = false\n"
     "        return !routeHeld\n",
     "        sessionArmed = false\n"
     "        return true\n"),
    ("disarming leaves the button armed", READERS,
     "        sessionArmed = false\n"
     "        return !routeHeld\n",
     "        return !routeHeld\n"),

    # What a failed begin leaves behind.
    ("a failed share begin leaves its owner", READERS,
     "    mutating func cancelShareRoute() { shareRoute = false }\n",
     "    mutating func cancelShareRoute() { }\n"),
    ("a failed share begin disarms the button", READERS,
     "    mutating func cancelShareRoute() { shareRoute = false }\n",
     "    mutating func cancelShareRoute() { shareRoute = false; sessionArmed = false }\n"),
    ("a failed session begin leaves its owner", READERS,
     "    mutating func cancelSession() { sessionArmed = false }\n",
     "    mutating func cancelSession() { }\n"),
    ("a failed session begin ends the share route", READERS,
     "    mutating func cancelSession() { sessionArmed = false }\n",
     "    mutating func cancelSession() { sessionArmed = false; shareRoute = false }\n"),

    # What the pass-through may capture.
    ("AppShare Microphone captures itself", HAL,
     "        guard let uid, !uid.isEmpty, uid != deviceUID else { return nil }\n",
     "        guard let uid, !uid.isEmpty else { return nil }\n"),
    ("an empty input is captured", HAL,
     "        guard let uid, !uid.isEmpty, uid != deviceUID else { return nil }\n",
     "        guard let uid, uid != deviceUID else { return nil }\n"),
    ("a real input is not captured", HAL,
     "        guard let uid, !uid.isEmpty, uid != deviceUID else { return nil }\n"
     "        return uid\n",
     "        guard let uid, !uid.isEmpty, uid != deviceUID else { return nil }\n"
     "        return nil\n"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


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
    status, output = run_in(exe, folder)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
