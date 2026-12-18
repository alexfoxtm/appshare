#!/bin/bash
# Scoped microphone receiver: a retired publication refuses offers, a replacement admits only its own
# recipient, generation and microphone permission, and cutting the socket revokes pairing.
#   Tests/checks/microphone-receiver/run.sh             compile and run the check
#   Tests/checks/microphone-receiver/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
