#!/bin/bash
# PairingKeyboardRoom (iOSClient/PairingKeyboardRoom.swift): the connect screen's room while a
# pairing card has the keyboard.
#   Tests/checks/pairing-keyboard-room/run.sh   compile and run the check
#   Tests/checks/pairing-keyboard-room/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
