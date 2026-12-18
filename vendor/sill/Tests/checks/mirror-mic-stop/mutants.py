"""One mutant of the Mirror microphone stop: the old `mirrorMicApp` guard is restored, so a stop
no longer ends the phone's session. It is compiled from a mutated copy of StreamCoordinator.swift
with the mirror-mic-stop check and must make it fail.

usage: mutants.py ROOT"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import harness  # noqa: E402

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(os.path.join(HERE, "..", "..", ".."))
MUTANTS = [
    ("a Mirror mic stop still waits for mirrorMicApp", harness.COORDINATOR,
     "            mirrorAudio?.micRequest = nil\n"
     "            if mirrorMicApp != nil || phoneMicrophoneSession != nil { clearMirrorMic(mirror.recipient) }\n",
     "            mirrorAudio?.micRequest = nil\n"
     "            if mirrorMicApp != nil { clearMirrorMic(mirror.recipient) }\n"),
]

caught = 0
with tempfile.TemporaryDirectory() as t:
    for name, rel, old, new in MUTANTS:
        source = open(os.path.join(ROOT, rel)).read()
        if source.count(old) != 1:
            print(f"NOT APPLIED {name}: pattern found {source.count(old)} times", flush=True)
            continue
        mutated = os.path.join(t, "StreamCoordinator.swift")
        with open(mutated, "w") as f:
            f.write(source.replace(old, new))
        exe = harness.build(harness.generate(ROOT, t, mutated), os.path.join(HERE, "main.swift"), t)
        code, output = harness.run(exe)
        caught += code != 0
        failed = [line for line in output.splitlines() if line.startswith("FAIL")]
        print(f"{'caught' if code != 0 else 'MISSED'} {name}: {len(failed)} failing"
              f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
