#!/bin/bash
# The approved phone's Space switch under Mirror control: the offer's consent marker, the strict
# kind 28 request, may it start, may it resume, what ends it, and the session's suspension.
#   Tests/checks/mirror-space-switch/run.sh             compile and run the check
#   Tests/checks/mirror-space-switch/run.sh --mutants   one-rule mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
