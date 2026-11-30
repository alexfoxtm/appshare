#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -emit-module -emit-library -module-name StreamProtocol Sources/StreamProtocol/MacTerminal.swift \
    -emit-module-path "$out/StreamProtocol.swiftmodule" -o "$out/libStreamProtocol.dylib"
swiftc -I "$out" -L "$out" -lStreamProtocol -Xlinker -rpath -Xlinker "$out" -parse-as-library \
    Sources/SillHost/HostMacTerminal.swift iOSClient/MacTerminalSessionStore.swift "$here/main.swift" -o "$out/check"
"$out/check" "$out"
