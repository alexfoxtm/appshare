#!/bin/bash
# PopOutPolicy (iOSClient): which new window answers which pop-out ask, and what the pop-out shows.
#   Tests/checks/popout-policy/run.sh             compile and run the check
#   Tests/checks/popout-policy/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
