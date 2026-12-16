#!/bin/bash
# The once-a-second Mirror pressure sweep: its wiring in StreamServer.swift and
# StreamCoordinator.swift read as text, and the per-second path run with the real
# ViewerCredit, MirrorPressure and AutoStreamPolicy.
#   Tests/checks/mirror-sweep/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/{FramePacing,MirrorPressure,AutoStreamPolicy}.swift "$here/main.swift" -o "$out/check"
"$out/check"
