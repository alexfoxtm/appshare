#!/bin/bash
# AutoStreamPolicy (Sources/SillHost/AutoStreamPolicy.swift) across viewers and timelines: what
# the auto-stream-policy check does not cover: several viewers on one interleaved timeline, idle
# split between healthy seconds, idle in the settle window, a legacy rate's whole timeline, and
# the exact fresh-evidence boundary after a toggle.
#   Tests/checks/auto-stream-timeline/run.sh             compile and run the check
#   Tests/checks/auto-stream-timeline/run.sh --mutants   one-line mutants of AutoStreamPolicy.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/{FramePacing,MirrorPressure,AutoStreamPolicy}.swift "$here/main.swift" -o "$out/check"
"$out/check"
