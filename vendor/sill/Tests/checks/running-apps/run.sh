#!/bin/bash
# RunningApps (Sources/SillHost/RunningApps.swift): which running apps the Running list shows.
# A regular app with no process id is one row, and a helper that owns its window is that row's choice.
#   Tests/checks/running-apps/run.sh             compile and run the check
#   Tests/checks/running-apps/run.sh --mutants   one-line mutants of RunningApps.swift and WindowPickerBroker.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
