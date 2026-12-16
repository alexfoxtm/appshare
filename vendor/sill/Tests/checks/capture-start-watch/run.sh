#!/bin/bash
# CaptureStartWatch (Sources/SillHost/CaptureStartWatch.swift): the one bound of a capture start,
# from the call to the first complete frame, driven with a fake clock. No ScreenCaptureKit, no stream,
# no window, no device: an answer in time, an answer at the deadline, a silent start, a late frame
# that is never shown, and a static screen after a good start that is not a stall. The wiring around
# the rule (WindowCapture and StreamCoordinator) is read as text, never run.
#   Tests/checks/capture-start-watch/run.sh             compile and run
#   Tests/checks/capture-start-watch/run.sh --mutants   one-line mutants of the rule and its wiring; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O -package-name SillHost Sources/SillHost/CaptureStartWatch.swift "$here/main.swift" -o "$out/check"
"$out/check"
