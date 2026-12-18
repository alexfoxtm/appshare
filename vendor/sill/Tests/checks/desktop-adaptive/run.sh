#!/bin/bash
# DesktopAdaptive (Sources/SillHost/DesktopAdaptive.swift) with AdaptiveFrameGate: the Desktop
# test toggle's on/off steps, the viewer ceiling on a plain viewport's enter and leave, and the
# pending picture handed over when the gate goes off.
#   Tests/checks/desktop-adaptive/run.sh             compile and run the check
#   Tests/checks/desktop-adaptive/run.sh --mutants   one-behavior mutants of DesktopAdaptive.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/DesktopAdaptive.swift Sources/SillHost/AdaptiveFrameGate.swift "$here/main.swift" -o "$out/check"
"$out/check"
