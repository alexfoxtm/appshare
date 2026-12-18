#!/bin/bash
# Issue #187: Settings › About's disabled tour rows are muted, say why they are unavailable, and
# What's New is not disabled just because Take the Tour is. Source text only.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O "$here/main.swift" -o "$out/check"
"$out/check"
