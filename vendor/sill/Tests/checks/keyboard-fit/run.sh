#!/bin/bash
# StreamFit (iOSClient/StreamFit.swift) with StreamZoom: the scoped viewer's fit above the iPad's software
# keyboard (TB-21): what a docked, floating or split keyboard and a hardware keyboard's bar take from the
# pane, the Mac window's fit, the drawn rect, and a touch's way back to the Mac window after each re-fit.
#   Tests/checks/keyboard-fit/run.sh            compile and run the check
#   Tests/checks/keyboard-fit/run.sh --mutants  one-line mutants of StreamFit.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
