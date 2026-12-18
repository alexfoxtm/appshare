#!/usr/bin/env python3
"""One-line mutants of the independent mirror's hang wiring and encoderHung's fallback guard.
Each mutant writes a copy of Sources/SillHost under .build/checks/mirror-hang-fallback and must
make check.py fail. usage: mutants.py
"""
import os
import shutil
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, "..", "..", ".."))
out = os.path.join(root, ".build", "checks", "mirror-hang-fallback", "mutants")
capture_path = os.path.join("Sources", "SillHost", "IndependentMirrorCapture.swift")
coordinator_path = os.path.join("Sources", "SillHost", "StreamCoordinator.swift")
capture = open(os.path.join(root, capture_path)).read()
coordinator = open(os.path.join(root, coordinator_path)).read()

MUTANTS = [
    ("the mirror's hang no longer reports its encoder",
     capture_path,
     "            if let encoder { onHung(encoder) }\n",
     ""),
    ("the mirror's hang no longer ends the mirror",
     capture_path,
     "            self?.lost()\n",
     ""),
    ("independentPipeline does not pass the hang callback",
     coordinator_path,
     "            }, onHung: { [weak self] enc in\n"
     "                Task { @MainActor in await self?.encoderHung(enc) }\n"
     "            })",
     "            })"),
    ("independentPipeline's hang callback does not reach encoderHung",
     coordinator_path,
     "            }, onHung: { [weak self] enc in\n"
     "                Task { @MainActor in await self?.encoderHung(enc) }\n",
     "            }, onHung: { [weak self] enc in\n"
     "                _ = enc\n"),
    ("independentPipeline's hang callback skips the main actor",
     coordinator_path,
     "Task { @MainActor in await self?.encoderHung(enc) }",
     "Task { await self?.encoderHung(enc) }"),
    ("a software-encoder hang also turns on the fallback",
     coordinator_path,
     "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {",
     "if !useSoftwareEncoder, enc.serial > returnSerial {"),
    ("a stale encoder hang undoes a hardware return",
     coordinator_path,
     "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {",
     "if !enc.software, !useSoftwareEncoder {"),
]

caught = 0
for index, (name, relative, old, new) in enumerate(MUTANTS, 1):
    text = capture if relative == capture_path else coordinator
    if text.count(old) != 1:
        print(f"M{index:02} NOT RUN  {name}: found {text.count(old)} times")
        continue
    directory = os.path.join(out, f"m{index:02}")
    for source_path in (capture_path, coordinator_path):
        destination = os.path.join(directory, source_path)
        os.makedirs(os.path.dirname(destination), exist_ok=True)
        open(destination, "w").write(
            text.replace(old, new, 1) if source_path == relative
            else open(os.path.join(root, source_path)).read())
    ran = subprocess.run([sys.executable, os.path.join(here, "check.py"), directory],
                         capture_output=True, text=True)
    if ran.returncode != 0:
        caught += 1
        print(f"M{index:02} CAUGHT   {name}")
    else:
        print(f"M{index:02} MISSED   {name}")

if os.path.isdir(out):
    shutil.rmtree(out)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
