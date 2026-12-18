#!/bin/bash
# Control Center and Notification Center make the scene inactive while the app stays on screen
# (issue #142): the App Windows sheet and Update from your Mac stay up, and only background closes
# them. Reads iOSClient/StreamScreen.swift and iOSClient/PickerCardGrid.swift as source text; does
# not compile or build the app.
#   Tests/checks/scene-inactive-sheets/run.sh             compile and run the check
#   Tests/checks/scene-inactive-sheets/run.sh --mutants   one-line mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
swiftc -O "$here/main.swift" -o "$out/check"
"$out/check"
