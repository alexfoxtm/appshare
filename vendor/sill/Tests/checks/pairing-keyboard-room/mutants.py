"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/pairing-keyboard-room/mutants/, never the file itself); the
pairing-keyboard-room check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "pairing-keyboard-room"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

ROOM = "iOSClient/PairingKeyboardRoom.swift"

MUTANTS = [
    # Which device and field focus give the card the keyboard's room.
    ("the room is given with nothing focused", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { true }"),
    ("the room is never given", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { false }"),
    ("an iPad editing gets the room too", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { editing }"),
    ("a phone not editing gets the room too", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone }"),
    ("either a phone or an edit gives the room", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone || editing }"),
    ("only an iPad editing gets the room", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { !isPhone && editing }"),
    ("only a phone not editing gives the room", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && !editing }"),
    ("an iPad with nothing focused gives the room", ROOM,
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone && editing }",
     "static func givesRoom(isPhone: Bool, editing: Bool) -> Bool { isPhone == editing }"),

    # What the card's room is when the footer is kept or left out.
    ("the footer is taken out even when it is left out", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight - footer : visibleHeight - footer\n"),
    ("the footer is never taken out", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight : visibleHeight\n"),
    ("the footer is added instead of taken out", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight + footer : visibleHeight\n"),
    ("the footer decision is inverted", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight : visibleHeight - footer\n"),
    ("the footer is added when it is left out", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight - footer : visibleHeight + footer\n"),
    ("the footer is taken out twice", ROOM,
     "        reservesFooter ? visibleHeight - footer : visibleHeight\n",
     "        reservesFooter ? visibleHeight - footer * 2 : visibleHeight\n"),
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
    mutated = source.replace(old, new)
    with open(os.path.join(folder, os.path.basename(rel)), "w") as copy:
        copy.write(mutated)
    exe = os.path.join(folder, "check")
    ok, log = module.build(CHECK, ROOT, exe, {rel: mutated})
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
