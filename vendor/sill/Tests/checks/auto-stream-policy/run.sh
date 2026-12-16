#!/bin/bash
# AutoStreamPolicy (Sources/SillHost/AutoStreamPolicy.swift): a remote Mirror's Auto long edge
# and rate, their hysteresis on one-second pressure samples, and the explicit choices they never
# move.
#   Tests/checks/auto-stream-policy/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/{FramePacing,MirrorPressure,AutoStreamPolicy}.swift "$here/main.swift" -o "$out/check"
"$out/check"
