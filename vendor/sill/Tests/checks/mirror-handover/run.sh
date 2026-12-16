#!/bin/bash
# Who takes the Mac's one Mirror slot: same-device replacement, Stop Control carry,
# and which waiting device moves up.
#   Tests/checks/mirror-handover/run.sh             compile and run the check
#   Tests/checks/mirror-handover/run.sh --mutants   each mutant must make it fail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
