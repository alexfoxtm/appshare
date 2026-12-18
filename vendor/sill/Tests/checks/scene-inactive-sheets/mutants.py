"""Mutants of StreamScreen.swift and PickerCardGrid.swift for issue #142: each changes one rule
and must make the scene-inactive-sheets check fail. usage: mutants.py"""
import os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", "scene-inactive-sheets")
os.makedirs(OUT, exist_ok=True)
STREAM = os.path.join(ROOT, "iOSClient/StreamScreen.swift")
PICKER = os.path.join(ROOT, "iOSClient/PickerCardGrid.swift")
stream_orig = open(STREAM).read()
picker_orig = open(PICKER).read()

# (description, file, old, new)
MUTANTS = [
    ("sheets dismissed again on inactive", "stream",
     "                overlay.view?.cancelFloatingScrub()\n            }\n            if phase == .background {\n",
     "                overlay.view?.cancelFloatingScrub()\n            }\n            if phase != .active {\n                windowPickerPresented = false\n                appleUpdatePresented = false\n            }\n            if phase == .background {\n"),
    ("App Windows sheet left open on background", "stream",
     "                windowPickerPresented = false\n                appleUpdatePresented = false\n",
     "                appleUpdatePresented = false\n"),
    ("Update left open on background", "stream",
     "                windowPickerPresented = false\n                appleUpdatePresented = false\n",
     "                windowPickerPresented = false\n"),
    ("latched modifiers stop resetting", "stream",
     "                modifiers = StreamModifiers()\n                scaleOpen = false; windowMenu = nil\n",
     "                scaleOpen = false; windowMenu = nil\n"),
    ("Aa ruler stops resetting", "stream",
     "                scaleOpen = false; windowMenu = nil\n",
     "                windowMenu = nil\n"),
    ("thumbnail menu stops resetting", "stream",
     "                scaleOpen = false; windowMenu = nil\n",
     "                scaleOpen = false\n"),
    ("background stops closing the composer", "stream",
     "                composerTarget = nil\n                client.closeMacTerminal(preserveVisibility: true)\n",
     "                client.closeMacTerminal(preserveVisibility: true)\n"),
    ("background stops closing the Terminal", "stream",
     "                composerTarget = nil\n                client.closeMacTerminal(preserveVisibility: true)\n",
     "                composerTarget = nil\n"),
    ("PickerCardGrid closes on inactive", "picker",
     "guard inline, phase == .background else { return }",
     "guard inline, phase != .active else { return }"),
    ("PickerCardGrid never closes on background", "picker",
     "            guard inline, phase == .background else { return }\n            client.closeWindowPicker()\n",
     "            guard inline, phase == .background else { return }\n"),
    ("ScopedWindowPicker closes on inactive", "stream",
     "            } else if phase == .background {\n                client.closeWindowPicker()\n",
     "            } else {\n                client.closeWindowPicker()\n"),
]

check = os.path.join(OUT, "check")
b = subprocess.run(["swiftc", "-O", os.path.join(HERE, "main.swift"), "-o", check], capture_output=True, text=True)
if b.returncode != 0:
    print(f"the check does not compile\n{b.stderr[:600]}"); sys.exit(1)

caught = 0
for name, which, old, new in MUTANTS:
    orig = stream_orig if which == "stream" else picker_orig
    if orig.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {orig.count(old)} times)"); continue
    stream_path = os.path.join(OUT, "mutant-StreamScreen.swift")
    picker_path = os.path.join(OUT, "mutant-PickerCardGrid.swift")
    open(stream_path, "w").write(stream_orig.replace(old, new) if which == "stream" else stream_orig)
    open(picker_path, "w").write(picker_orig.replace(old, new) if which == "picker" else picker_orig)
    r = subprocess.run([check, stream_path, picker_path], capture_output=True, text=True, timeout=300)
    failed = [l[5:] for l in r.stdout.splitlines() if l.startswith("FAIL")]
    ok = r.returncode != 0
    caught += ok
    print(f"{'caught' if ok else 'MISSED'} {name}: {len(failed)} failing, e.g. {[f[:90] for f in failed[:2]]}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
