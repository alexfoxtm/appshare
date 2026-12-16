#!/bin/bash
# usage: build.sh WT OUT [RemovableVolumesAccess.swift override]
# Compiles Removable Volumes' words and rules (Sources/SillMenuBar/RemovableVolumesAccess.swift,
# the Swift standard library and Darwin only) with this check's main.swift. No AppKit, no TCC, no window.
WT=$1; OUT=$2; T=$(mktemp -d)
cp "${3:-$WT/Sources/SillMenuBar/RemovableVolumesAccess.swift}" "$T/RemovableVolumesAccess.swift"
cp "$(dirname "$0")/main.swift" "$T/main.swift"
swiftc -O "$T"/*.swift -o "$OUT" 2>&1 | grep -E "error" ; rm -rf "$T"
