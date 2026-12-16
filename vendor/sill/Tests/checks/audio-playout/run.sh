#!/bin/bash
# AudioPlayout (Sources/SillAudio/AudioPlayout.swift), the device's playout of the Mac's sound, on a simulated
# clock (docs/audio-plan.md §7.2, H3): the floor, the need and its cover, the picture's lag and the guard,
# placement and the packet in hand, late packets, duplicates, gaps and joins, drift by single frames,
# jumps and steps, fades; scenarios, then 5,000 random runs against the invariants.
#   Tests/checks/audio-playout/run.sh [RUNS]      compile and run (RUNS random runs, 5,000 by default)
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillAudio/AudioPlayout.swift "$here/main.swift" -o "$out/check"
"$out/check" "$@"
