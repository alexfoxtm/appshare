#!/bin/bash
# The Mirror microphone stop: its own functions copied from StreamCoordinator.swift and driven
# with fakes. A phone mic armed during a Mirror is disarmed by Use device microphones off
# (advertised 0) and by the driver going away; the route ends, the phone is told
# microphone.stopped, and the 350 ms watch stops republishing. Opens no audio device.
#   Tests/checks/mirror-mic-stop/run.sh             compile and run the check
#   Tests/checks/mirror-mic-stop/run.sh --mutants   restore the mirrorMicApp guard; it must fail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/harness.py" "$root" "$out"
