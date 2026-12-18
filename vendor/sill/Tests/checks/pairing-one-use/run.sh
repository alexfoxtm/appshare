#!/bin/bash
# PairingWindow's one-use QR and typed code (Sources/SillHost/PairingWindow.swift,
# Sources/StreamProtocol/OneUsePairCode.swift): one use, five tries, expiry, Codes Match and the
# comparison's answer naming its request.
#   Tests/checks/pairing-one-use/run.sh
#   Tests/checks/pairing-one-use/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
