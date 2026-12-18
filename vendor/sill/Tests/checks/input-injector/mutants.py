"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/input-injector/mutants/, never the file itself); the input-injector check must
fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = "input-injector"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

SOURCE = "Sources/SillHost/InputInjector.swift"

MUTANTS = [
    # The private, tagged event source.
    ("the source is the HID table's", "CGEventSource(stateID: .privateState)",
     "CGEventSource(stateID: .hidSystemState)"),
    ("injected events are not tagged", "source.userData = DarkenPolicy.eventTag",
     "source.userData = 0"),
    ("a missing source reports a post", "guard source != nil else { return false }",
     "guard source != nil else { return true }"),

    # Pointer and scroll events use it and restore the flags.
    ("pointer events skip the private source", "CGEvent(mouseEventSource: source",
     "CGEvent(mouseEventSource: nil"),
    ("pointer events drop the held modifiers",
     "mouseCursorPosition: location, mouseButton: button) else { return false }\n"
     "        event.flags = effectiveMouseFlags()",
     "mouseCursorPosition: location, mouseButton: button) else { return false }\n"
     "        event.flags = []"),
    ("scroll events skip the private source", "CGEvent(scrollWheelEvent2Source: source",
     "CGEvent(scrollWheelEvent2Source: nil"),
    ("scroll events drop the held modifiers",
     "wheel1: wheel1, wheel2: wheel2, wheel3: 0) else { return }\n"
     "        event.flags = effectiveMouseFlags()",
     "wheel1: wheel1, wheel2: wheel2, wheel3: 0) else { return }\n"
     "        event.flags = []"),

    # The flags a click or chord keeps.
    ("command is not a click modifier",
     "modifierBits = KeyStrokes.shift | KeyStrokes.control | KeyStrokes.option | KeyStrokes.command",
     "modifierBits = KeyStrokes.shift | KeyStrokes.control | KeyStrokes.option"),
    ("a dry run reads the HID table", "dryRun ? 0 : CGEventSource.flagsState(.hidSystemState).rawValue",
     "CGEventSource.flagsState(.hidSystemState).rawValue"),
    ("a click drops the device-held modifiers", "keys.heldFlags | (hidFlags & Self.modifierBits)",
     "hidFlags & Self.modifierBits"),
    ("a chord drops the device-held modifiers",
     "keys.heldFlags | (hidFlags & (GestureChords.modifierBits | KeyStrokes.capsLock))",
     "hidFlags & (GestureChords.modifierBits | KeyStrokes.capsLock)"),
    ("a chord drops caps lock",
     "keys.heldFlags | (hidFlags & (GestureChords.modifierBits | KeyStrokes.capsLock))",
     "keys.heldFlags | (hidFlags & GestureChords.modifierBits)"),
    ("a chord ignores the modifiers held before it",
     "KeyStrokes.chord(virtualKey: keyCode, flags: flags, before: before)",
     "KeyStrokes.chord(virtualKey: keyCode, flags: flags, before: 0)"),

    # Which button owns a drag.
    ("a right drag is posted as the left button",
     "else if right.isDown { type = .rightMouseDragged; button = .right; clicks = right.clicks }",
     "else if right.isDown { type = .rightMouseDragged; button = .left; clicks = right.clicks }"),
    ("pen fields take over a right drag",
     "if let tablet, action == .move, !(right.isDown && !left.isDown) {",
     "if let tablet, action == .move {"),
]

caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, SOURCE)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    mutant = os.path.join(folder, "InputInjector.swift")
    with open(mutant, "w") as copy:
        copy.write(source.replace(old, new))
    result = subprocess.run(
        ["bash", os.path.join(HERE, "run.sh"), mutant],
        capture_output=True, text=True,
    )
    output = result.stdout + result.stderr
    failed = [line for line in output.splitlines() if line.startswith("FAIL")]
    hit = result.returncode != 0
    caught += hit
    crash = f" (crashed: exit {result.returncode})" if result.returncode < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
