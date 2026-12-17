#!/bin/bash
# MicrophoneTrustPrompt: the Mac's one question per pairing. Allow saves the grant once and settles
# it, a second Allow asks nothing more, Don't Allow saves nothing and keeps the pairing, and a
# failed save keeps the question open. The alert names the phone, explains what it sends and that
# AppShare asks once, and leaves Return on Don't Allow. Also reads the wiring as text: needs-trust
# schedules it on the run loop, one per pairing, and Allow saves through the grant's own path.
#   Tests/checks/mic-trust-prompt/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
