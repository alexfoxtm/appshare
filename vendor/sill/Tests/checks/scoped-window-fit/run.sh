#!/bin/bash
# ScopedWindowFit (Sources/SillHost/ScopedWindowFit.swift): the Mac-point size a scoped share asks
# of the shared window. A tablet-class area, from 600 points up to the 1024-point floor, is widened
# at the same aspect when desktop layout is on, then shrunk whole into the display's visible frame.
# A phone, a cover, a resolved terminal session and desktop layout off stay 1:1. The capture of
# that size goes through CaptureScale and stays inside the capture of the visible frame.
#   Tests/checks/scoped-window-fit/run.sh             compile and run the check
#   Tests/checks/scoped-window-fit/run.sh --mutants   one-line mutants of ScopedWindowFit.swift
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
