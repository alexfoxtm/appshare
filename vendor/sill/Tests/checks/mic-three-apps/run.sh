#!/bin/bash
# Three apps at once hear the phone microphone switch (design v2.1, "Three-app acceptance"): one
# reader following the Mac's default input, one pinned to AppShare Microphone and one already
# running before the arm, through the real temporary default-input route and a reference model of
# the pass-through. No audio device is opened and no default is changed.
#   Tests/checks/mic-three-apps/run.sh             compile and run the check
#   Tests/checks/mic-three-apps/run.sh --mutants   one-line mutants of the model and the route; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
