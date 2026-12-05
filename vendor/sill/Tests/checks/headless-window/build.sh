#!/bin/bash
# usage: build.sh ROOT OUT
# Compiles HeadlessWindowPolicy.swift (its StreamProtocol import stripped) with DesktopDisplays.swift.
SELF="$(cd "$(dirname "$0")" && pwd)"
ROOT="$1"
OUT="$2"
T=$(mktemp -d)
cp "$ROOT/Sources/StreamProtocol/DesktopDisplays.swift" "$T/"
sed '/^import StreamProtocol$/d' "$ROOT/Sources/SillHost/HeadlessWindowPolicy.swift" > "$T/HeadlessWindowPolicy.swift"
sed '/^import StreamProtocol$/d' "$ROOT/Sources/SillHost/DisplayTopology.swift" > "$T/DisplayTopology.swift"
cp "$SELF/main.swift" "$T/main.swift"
cp "$SELF/../swift-source-tokens.swift" "$T/swift-source-tokens.swift"
swiftc -O "$T/"*.swift -o "$OUT"
status=$?
rm -rf "$T"
exit $status
