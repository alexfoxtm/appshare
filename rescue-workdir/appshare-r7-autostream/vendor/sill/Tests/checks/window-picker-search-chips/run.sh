#!/bin/bash
# WindowPickerLocalFilter (iOSClient/WindowPickerSearchChips.swift): typing narrows the rows the
# device already holds, chips count windows per app, and a miss says "No windows match".
#   Tests/checks/window-picker-search-chips/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/WindowPickerSearchChips.swift "$here/main.swift" -o "$out/check"
"$out/check"
