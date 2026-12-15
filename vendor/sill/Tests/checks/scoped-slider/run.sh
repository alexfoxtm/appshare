#!/bin/bash
# ScopedSlider (kind 219) and ScopedSliderSession (Sources/SillHost/ScopedSliderSession.swift), driven with a fake Mac
# slider. Compiled with the files in module.txt as one module.
#   Tests/checks/scoped-slider/run.sh             compile and run the check
#   Tests/checks/scoped-slider/run.sh --mutants   one-line mutants of the session; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
