#!/bin/bash
# usage: build.sh WT OUT [FILE.swift override...]: Sources/IPadRefresh as one module with main.swift.
# An override replaces the source file of the same name (the mutants use it).
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)"
WT="$1"; OUT="$2"; shift 2; T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cp "$WT/Sources/IPadRefresh/"*.swift "$T/"
for f in "$@"; do cp "$f" "$T/$(basename "$f")"; done
cp "$SELF/main.swift" "$T/main.swift"
swiftc "$T/"*.swift -o "$OUT"
