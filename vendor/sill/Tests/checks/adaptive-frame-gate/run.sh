#!/bin/bash
# Pure capture admission policy with a caller-supplied monotonic clock and synthetic frames.
#   Tests/checks/adaptive-frame-gate/run.sh             compile and run the check
#   Tests/checks/adaptive-frame-gate/run.sh --mutants   one-behavior mutants of the gate; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/AdaptiveFrameGate.swift "$here/main.swift" -o "$out/check"
"$out/check"
