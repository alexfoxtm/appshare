#!/bin/bash
# DeviceAccess: pairing is the only permission (issue #488). Every feature passes for a paired
# device and fails for an unpaired one, and the production wiring keeps no per-feature switch of
# its own (file receive, Terminal, the microphone's trust, the microphone master switch).
#   Tests/checks/device-access/run.sh             compile and run the check
#   Tests/checks/device-access/run.sh --mutants   one-line mutants of DeviceAccess.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
