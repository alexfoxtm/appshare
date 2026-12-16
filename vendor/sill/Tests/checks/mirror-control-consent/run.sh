#!/bin/bash
# The Mac-approved Mirror control wire and rule, and the person's Stop Control hold, with no
# display, socket or person.
#   Tests/checks/mirror-control-consent/run.sh             compile and run the check
#   Tests/checks/mirror-control-consent/run.sh --mutants   each mutant must make it fail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
