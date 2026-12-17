#!/bin/bash
# A Mirror viewer's requested FPS and pixel limit made effective, and the request's way to the
# Mac encoder: MirrorStreamLimits and StreamRate compiled; the encoder, server and coordinator
# wiring read as text.
#   Tests/checks/mirror-stream-limits/run.sh             compile and run the check
#   Tests/checks/mirror-stream-limits/run.sh --mutants   each mutant must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
