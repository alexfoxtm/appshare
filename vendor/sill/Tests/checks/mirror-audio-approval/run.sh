#!/bin/bash
# The Mirror's sound and microphone approval: the pure state compiled and run, and each mutant
# of it must fail the check.
#   Tests/checks/mirror-audio-approval/run.sh             compile and run the check
#   Tests/checks/mirror-audio-approval/run.sh --mutants   each mutant must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
