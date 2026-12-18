"""Each mutant changes one behavior of StreamCoordinator.encoderHung in a copy of the source (never
the file itself); the encoder-hang-fallback check must fail on every one.

usage: mutants.py ROOT
       (or run.sh --mutants)"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
SOURCE = "Sources/SillHost/StreamCoordinator.swift"

EARLY = (
    "        if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {\n"
    "            enterSoftwareFallback(afterHang: true)\n"
    "        }\n"
    "        if let share = scopedShare, share.publication.singleWindowID != nil, enc === encoder {\n"
    "            resetViewerMode(share.publication.recipient)\n"
    "            return\n"
    "        }\n"
    "        if let mirror = mirrorCapture, enc === encoder {\n"
    "            resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")\n"
    "            republishPickers()\n"
    "            return\n"
    "        }\n"
)
RESET_FIRST = (
    "        if let share = scopedShare, share.publication.singleWindowID != nil, enc === encoder {\n"
    "            resetViewerMode(share.publication.recipient)\n"
    "            return\n"
    "        }\n"
    "        if let mirror = mirrorCapture, enc === encoder {\n"
    "            resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")\n"
    "            republishPickers()\n"
    "            return\n"
    "        }\n"
    "        if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {\n"
    "            enterSoftwareFallback(afterHang: true)\n"
    "        }\n"
)

MUTANTS = [
    ("the mode resets its session before the fallback",
     EARLY, RESET_FIRST),
    ("a software hang counts as a hardware one",
     "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {",
     "if enc.software, !useSoftwareEncoder, enc.serial > returnSerial {"),
    ("the fallback runs again while already on software",
     "if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {",
     "if !enc.software, useSoftwareEncoder, enc.serial > returnSerial {"),
    ("a stale encoder report turns the fallback on",
     "enc.serial > returnSerial {",
     "enc.serial >= 0 {"),
    ("the hang is not marked as a hang",
     "enterSoftwareFallback(afterHang: true)",
     "enterSoftwareFallback(afterHang: false)"),
    ("the single-window condition is dropped",
     "if let share = scopedShare, share.publication.singleWindowID != nil, enc === encoder {",
     "if let share = scopedShare, enc === encoder {"),
    ("the single-window session is not reset",
     "resetViewerMode(share.publication.recipient)\n            return",
     "resetViewerMode(share.publication.recipient)"),
    ("the single-window branch no longer returns",
     "resetViewerMode(share.publication.recipient)\n            return",
     "resetViewerMode(share.publication.recipient)\n            _ = share"),
    ("the Mirror session is not reset with its retry note",
     "resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")",
     "resetViewerMode(mirror.recipient)"),
    ("the Mirror's pickers are not republished",
     "resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")\n            republishPickers()\n            return",
     "resetViewerMode(mirror.recipient, note: \"The video encoder stopped. Choose Full Screen Mirror to try again.\")\n            return"),
]

caught = 0
with tempfile.TemporaryDirectory() as t:
    exe = os.path.join(t, "check")
    build = subprocess.run(["swiftc", "-O", os.path.join(HERE, "main.swift"), "-o", exe],
                           capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stdout + build.stderr, flush=True)
        sys.exit(2)
    for name, old, new in MUTANTS:
        source = open(os.path.join(ROOT, SOURCE)).read()
        if source.count(old) != 1:
            print(f"NOT APPLIED {name}: pattern found {source.count(old)} times", flush=True)
            continue
        mutated = os.path.join(t, "StreamCoordinator.swift")
        with open(mutated, "w") as f:
            f.write(source.replace(old, new))
        env = dict(os.environ, ENCODER_HANG_SOURCE=mutated)
        result = subprocess.run([exe], capture_output=True, text=True, env=env)
        failed = [line[5:] for line in result.stdout.splitlines() if line.startswith("FAIL")]
        hit = result.returncode != 0
        caught += hit
        print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing"
              f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
