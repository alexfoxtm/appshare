#!/bin/bash
# ViewerResizePolicy (Sources/SillHost/ViewerResizePolicy.swift): one shared app can keep its size.
# Launched as the host is: no key, a blank -keepWindowSizeApp, and -keepWindowSizeApp com.apple.TextEdit.
#   Tests/checks/viewer-resize/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/ViewerResizePolicy.swift "$here/main.swift" -o "$out/check"
"$out/check"
"$out/check" -keepWindowSizeApp " "
"$out/check" -keepWindowSizeApp com.apple.TextEdit
