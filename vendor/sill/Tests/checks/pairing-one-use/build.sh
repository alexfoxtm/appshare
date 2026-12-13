#!/bin/bash
# usage: build.sh WT OUT
# One module: StreamProtocol, the pairing window, and the files it names. Nothing in WT is changed.
set -e
SELF="$(cd "$(dirname "$0")" && pwd)"
WT="$1"; OUT="$2"; T=$(mktemp -d)
cp "$WT/Sources/StreamProtocol/"*.swift "$T/"
sed '/^import StreamProtocol$/d' "$WT/Sources/SillHost/AddressList.swift" > "$T/AddressList.swift"
sed '/^import StreamProtocol$/d' "$WT/Sources/SillHost/PairingWindow.swift" > "$T/PairingWindow.swift"
cp "$WT/Sources/SillHost/OriginPolicy.swift" "$T/"
sed '/^import StreamProtocol$/d' "$WT/Sources/SillHost/DoorPolicy.swift" > "$T/DoorPolicy.swift"
cp "$SELF/main.swift" "$T/main.swift"
swiftc -O -package-name sill "$T/"*.swift -o "$OUT" 2>&1 | grep -E "error" || true
rm -rf "$T"
