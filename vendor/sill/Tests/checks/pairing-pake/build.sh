#!/bin/bash
# usage: build.sh WT OUT
# One module: StreamProtocol's sources and this check's main. Nothing in WT is changed.
set -e
SELF="$(cd "$(dirname "$0")" && pwd)"
WT="$1"; OUT="$2"; T=$(mktemp -d)
cp "$WT/Sources/StreamProtocol/"*.swift "$T/"
cp "$SELF/main.swift" "$T/main.swift"
swiftc -O -package-name sill "$T/"*.swift -o "$OUT" 2>&1 | grep -E "error" || true
rm -rf "$T"
