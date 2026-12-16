#!/bin/bash
# ScopedFocusSampler (Sources/SillHost/ScopedFocusSample.swift), driven with a fake clock, a fake window
# check and fake Accessibility answers. Compiled with the files in module.txt as one module.
#   Tests/checks/scoped-focus-sample/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
