#!/bin/bash
# design-tokens (Sources/StreamProtocol/DesignTokens.swift): the shared design contract the Mac host
# and the iPhone/iPad viewer read. Compiles it with this folder's main.swift (module.txt).
#   Tests/checks/design-tokens/run.sh             compile and run the check
#   Tests/checks/design-tokens/run.sh --mutants   one-behavior mutants of DesignTokens.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
