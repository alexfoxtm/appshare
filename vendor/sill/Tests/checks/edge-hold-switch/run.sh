#!/bin/bash
# EdgeHoldSwitch (iOSClient/EdgeHoldSwitch.swift): a press-and-hold on the left or right edge of the
# Apple window-mode stage steps to the adjacent approved window. The lift does not click.
#   Tests/checks/edge-hold-switch/run.sh             compile and run the check
#   Tests/checks/edge-hold-switch/run.sh --mutants   one-line mutants of EdgeHoldSwitch.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
swiftc -O iOSClient/EdgeHoldSwitch.swift "$here/main.swift" -o "$out/check"
"$out/check"
