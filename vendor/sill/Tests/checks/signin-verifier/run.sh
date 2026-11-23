#!/bin/bash
# The sign-in verifier's kernel proof and contract (Sources/SignInVerifierCore), unprivileged, with real loopback
# sockets to a child fixture server (README.md).
#   Tests/checks/signin-verifier/run.sh             compile and run the check
#   Tests/checks/signin-verifier/run.sh --mutants   one-place mutants of the proof; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
