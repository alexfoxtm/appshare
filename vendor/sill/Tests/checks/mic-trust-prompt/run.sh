#!/bin/bash
# MicrophoneTrustPrompt: the Mac's one question per pairing. Allow saves the grant once and settles
# it, a second Allow asks nothing more, Don't Allow saves nothing and keeps the pairing, and a
# failed save keeps the question open. The alert names the phone, explains what it sends and that
# AppShare asks once, and leaves Return on Don't Allow. Also reads the wiring as text: needs-trust
# schedules it on the run loop, one per pairing, Allow saves through the grant's own path, and the
# question activates AppShare with the ignoring form before its modal loop.
#   Tests/checks/mic-trust-prompt/run.sh             compile and run the check
#   Tests/checks/mic-trust-prompt/run.sh --mutants   one-line mutants of MicrophoneTrustPrompt.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
