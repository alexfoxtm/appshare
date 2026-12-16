#!/bin/bash
# AutoStreamPolicy (Sources/SillHost/AutoStreamPolicy.swift): a remote Mirror's Auto long edge
# and rate, their hysteresis on one-second pressure samples, and the explicit choices they never
# move.
#   Tests/checks/auto-stream-policy/run.sh             compile and run the check
#   Tests/checks/auto-stream-policy/run.sh --mutants   one-line mutants of AutoStreamPolicy.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
swiftc -O Sources/SillHost/{FramePacing,MirrorPressure,AutoStreamPolicy}.swift "$here/main.swift" -o "$out/check"
"$out/check"
