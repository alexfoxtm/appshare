#!/bin/bash
# AppShare tour policy, persistence, copy and layout checks.
#   Tests/checks/tour/run.sh             compile and run the check
#   Tests/checks/tour/run.sh --mutants   one-line mutants of TourPolicy.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O iOSClient/TourPolicy.swift iOSClient/PhonePortraitLayout.swift iOSClient/DuoPosture.swift iOSClient/TouchHold.swift \
  iOSClient/PhoneKeyRow.swift iOSClient/PhoneKeyboardLift.swift iOSClient/FullScreenPolicy.swift \
  iOSClient/HardwareKeyboardPolicy.swift \
  Sources/StreamProtocol/AppShareSurfaces.swift "$here/../swift-source-tokens.swift" "$here/main.swift" -o "$out/check"
"$out/check"
