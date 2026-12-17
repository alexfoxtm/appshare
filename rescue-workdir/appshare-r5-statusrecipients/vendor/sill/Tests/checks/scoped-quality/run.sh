#!/bin/bash
# A scoped share's settings (kind 17) and the quality it applies (kind 16): the pure decisions
# compiled, and the coordinator's wiring read as text.
#   Tests/checks/scoped-quality/run.sh             compile and run the check
#   Tests/checks/scoped-quality/run.sh --mutants   each mutant must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
