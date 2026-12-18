#!/bin/bash
# An independent Mirror's hung hardware encoder reaches the coordinator's fallback (issue #164):
# the mirror still ends with its note, and the same encoderHung guard switches later streams to
# software; a software-encoder hang still only ends that mirror. Reads the source as text.
#   Tests/checks/mirror-hang-fallback/run.sh             check the source
#   Tests/checks/mirror-hang-fallback/run.sh --mutants   one-line mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
python3 "$here/check.py" "$root"
