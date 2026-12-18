#!/usr/bin/env python3
"""One-line mutants of claimBackgroundHold in StreamCoordinator.swift. Each is written to a copy in
.build/checks/background-hold and must make check.py fail.
usage: mutants.py
"""
import os
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, "..", "..", ".."))
out = os.path.join(root, ".build", "checks", "background-hold")
os.makedirs(out, exist_ok=True)
source = open(os.path.join(root, "Sources", "SillHost", "StreamCoordinator.swift")).read()

MUTANTS = [
    ("the hold is canceled before the lookup",
     "        }\n        // The hold stays until the window is proven: a failed or not-yet-listed lookup leaves it",
     "        }\n        cancelBackgroundHold()\n        // The hold stays until the window is proven: a failed or not-yet-listed lookup leaves it"),
    ("a missing window is silent",
     '                self.sessionLog.notice("bg.holdClaim.missingWindow win=\\(hold.windowID)")\n'
     "                self.sendScopedList(to: connection, switchFailed: true)",
     '                self.sessionLog.notice("bg.holdClaim.missingWindow win=\\(hold.windowID)")'),
    ("a missing window clears the hold",
     '                self.sessionLog.notice("bg.holdClaim.missingWindow win=\\(hold.windowID)")\n'
     "                self.sendScopedList(to: connection, switchFailed: true)",
     '                self.sessionLog.notice("bg.holdClaim.missingWindow win=\\(hold.windowID)")\n'
     "                self.cancelBackgroundHold()"),
    ("a successful grant keeps the hold",
     "            if ok {\n"
     "                if self.backgroundHold?.generation == hold.generation { self.cancelBackgroundHold() }\n"
     "            } else if current() {",
     "            if ok {\n"
     "                _ = hold\n"
     "            } else if current() {"),
    ("a refused grant is silent",
     "            } else if current() {\n"
     "                self.sendScopedList(to: connection, switchFailed: true)\n"
     "            }",
     "            } else if current() {\n"
     "                _ = hold\n"
     "            }"),
    ("a refused grant clears the hold",
     "            } else if current() {\n"
     "                self.sendScopedList(to: connection, switchFailed: true)\n"
     "            }",
     "            } else if current() {\n"
     "                self.cancelBackgroundHold()\n"
     "            }"),
    ("an expired hold still publishes",
     "                    && self.backgroundHold?.generation == hold.generation\n"
     "                    && self.grantEpoch == epoch",
     "                    && self.grantEpoch == epoch"),
    ("the claim cancels as it looks the window up",
     "            let (content, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)\n"
     "            guard current() else { return }",
     "            self.cancelBackgroundHold()\n"
     "            let (content, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)\n"
     "            guard current() else { return }"),
]

caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    if source.count(old) != 1:
        print(f"M{index:02} NOT RUN  {name}: found {source.count(old)} times")
        continue
    directory = os.path.join(out, f"m{index:02}")
    os.makedirs(directory, exist_ok=True)
    copy = os.path.join(directory, "StreamCoordinator.swift")
    open(copy, "w").write(source.replace(old, new, 1))
    ran = subprocess.run([sys.executable, os.path.join(here, "check.py"), copy],
                         capture_output=True, text=True)
    if ran.returncode != 0:
        caught += 1
        print(f"M{index:02} CAUGHT   {name}")
    else:
        print(f"M{index:02} MISSED   {name}")

print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
