#!/bin/bash
# The host wiring's pure rules (Sources/SillHost/MicrophoneReaders.swift and HALMicrophoneOutput.swift):
# the feed writer is never an allowed reader, the share and the phone's button are two owners of one
# binding and one route, and the pass-through never captures AppShare Microphone itself.
#   Tests/checks/mic-wiring/run.sh
#   Tests/checks/mic-wiring/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
