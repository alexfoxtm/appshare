#!/bin/bash
# EncoderIdentity (Sources/SillHost/EncoderIdentity.swift): what a measured VideoToolbox
# identity means. Unknown stays unknown, a measured software session is never hardware, and a
# created session takes the size only when the identity does not contradict it.
#   Tests/checks/encoder-identity/run.sh             compile and run the check
#   Tests/checks/encoder-identity/run.sh --mutants   one-behavior mutants of EncoderIdentity.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/EncoderIdentity.swift "$here/main.swift" -o "$out/check"
"$out/check"
