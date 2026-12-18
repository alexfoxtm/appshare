#!/bin/bash
# MicrophoneGrant: one microphone grant per pairing identity in the protected trust list, the first
# arm asking once and later arms not, revoke keeping the pairing, and old trust lists unchanged.
#   Tests/checks/mic-trust/run.sh             compile and run the check
#   Tests/checks/mic-trust/run.sh --mutants   one-line mutants of MicrophoneGrant.swift and PairedDevice's grant; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
