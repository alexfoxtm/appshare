#!/bin/bash
#   Tests/checks/inline-field/run.sh            the check
#   Tests/checks/inline-field/run.sh --mutants  one-line mutants of InlineFieldEditor; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
