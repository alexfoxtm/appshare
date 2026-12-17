#!/bin/bash
# DesktopAdaptive (Sources/SillHost/DesktopAdaptive.swift) with AdaptiveFrameGate: the Desktop
# test toggle's on/off steps, the viewer ceiling on a plain viewport's enter and leave, and the
# pending picture handed over when the gate goes off.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/DesktopAdaptive.swift Sources/SillHost/AdaptiveFrameGate.swift "$here/main.swift" -o "$out/check"
"$out/check"
