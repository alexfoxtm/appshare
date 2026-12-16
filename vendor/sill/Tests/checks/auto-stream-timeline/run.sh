#!/bin/bash
# AutoStreamPolicy (Sources/SillHost/AutoStreamPolicy.swift) across viewers and timelines: what
# the auto-stream-policy check does not cover: several viewers on one interleaved timeline, idle
# split between healthy seconds, idle in the settle window, a legacy rate's whole timeline, and
# the exact fresh-evidence boundary after a toggle.
#   Tests/checks/auto-stream-timeline/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/{FramePacing,MirrorPressure,AutoStreamPolicy}.swift "$here/main.swift" -o "$out/check"
"$out/check"
