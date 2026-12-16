#!/bin/bash
# ScopedWindowFit (Sources/SillHost/ScopedWindowFit.swift): the host asks the shared window for
# no size. size returns nil for every viewport, so the host writes no position and no size and the
# window the person left stays. raisesToFloor, note and scaleText still describe a fit already
# recorded; they do not resize. A mutant that makes size return a rectangle again fails.
#   Tests/checks/scoped-window-fit/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
