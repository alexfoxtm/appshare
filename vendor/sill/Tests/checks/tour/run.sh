#!/bin/bash
# AppShare tour policy, persistence, copy and layout checks.
#   Tests/checks/tour/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/TourPolicy.swift iOSClient/PhonePortraitLayout.swift iOSClient/DuoPosture.swift iOSClient/TouchHold.swift \
  iOSClient/PhoneKeyRow.swift iOSClient/PhoneKeyboardLift.swift iOSClient/FullScreenPolicy.swift \
  iOSClient/HardwareKeyboardPolicy.swift \
  Sources/StreamProtocol/AppShareSurfaces.swift "$here/main.swift" -o "$out/check"
"$out/check"
