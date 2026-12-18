#!/bin/bash
# WindowGroup (Sources/SillHost/WindowGroup.swift): what belongs to one shared window (issue #340).
#   Tests/checks/window-group/run.sh             compile and run
#   Tests/checks/window-group/run.sh --mutants   one-line mutants of WindowGroup.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/WindowGroup.swift "$here/main.swift" -o "$out/check"
"$out/check"
