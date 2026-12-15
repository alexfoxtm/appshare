#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -package-name sill -emit-module -emit-library -module-name StreamProtocol Sources/StreamProtocol/*.swift \
    -emit-module-path "$out/StreamProtocol.swiftmodule" -o "$out/libStreamProtocol.dylib"
bridge="$root/Sources/MacTerminalBridge"
printf 'module MacTerminalBridge { header "%s/include/MacTerminalBridge.h" export * }\n' "$bridge" > "$out/module.modulemap"
clang -c -I "$bridge/include" "$bridge/MacTerminalBridge.c" -o "$out/bridge.o"
options=(-I "$out" -L "$out" -lStreamProtocol -Xlinker -rpath -Xlinker "$out" -parse-as-library -package-name AppShare)
swiftc "${options[@]}" "$out/bridge.o" Sources/SillHost/{HostMacTerminal,MacTerminalKeeper,MacTerminalCleanupJournal,HostIdentity,OriginPolicy}.swift \
    iOSClient/{MacTerminalSessionStore,SavedMacs}.swift "$here"/{stream-fixture,main}.swift -o "$out/check"
"$out/check" "$out"
swiftc "${options[@]}" "$out/bridge.o" Sources/SillHost/{HostMacTerminal,MacTerminalKeeper,MacTerminalCleanupJournal,MacTerminalProcess,MacTerminalShell}.swift \
    "$here"/{stream-fixture,restart}.swift -o "$out/restart"
"$out/restart" "$out"
