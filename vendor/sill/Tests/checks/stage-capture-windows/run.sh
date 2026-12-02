#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/StageCaptureWindows.swift Sources/SillHost/WindowRestore.swift "$here/main.swift" -o "$out/check"
"$out/check"
