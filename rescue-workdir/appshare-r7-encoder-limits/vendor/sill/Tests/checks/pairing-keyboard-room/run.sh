#!/bin/bash
# PairingKeyboardRoom (iOSClient/PairingKeyboardRoom.swift): the connect screen's room while a
# pairing card has the keyboard.
#   Tests/checks/pairing-keyboard-room/run.sh   compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/PairingKeyboardRoom.swift "$here/main.swift" -o "$out/check"
"$out/check"
