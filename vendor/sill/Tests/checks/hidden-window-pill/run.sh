#!/bin/bash
# HiddenWindowMarker (iOSClient/HiddenWindowPill.swift): which main-list rows show the Hidden capsule.
# Compiled with HIDDEN_PILL_CHECK as one module (module.txt; ../module.py), so only the marker compiles.
#   Tests/checks/hidden-window-pill/run.sh             compile and run the check
#   Tests/checks/hidden-window-pill/run.sh --mutants   one-line mutants of HiddenWindowPill.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
