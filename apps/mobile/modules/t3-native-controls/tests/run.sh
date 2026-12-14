#!/bin/bash
set -euo pipefail
module_dir=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(xcrun --find swiftc)
sdk=$(xcrun --sdk macosx --show-sdk-path)
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
# The restore budget is pure Swift; the UIKit half needs a physical device.
"$compiler" -sdk "$sdk" \
  "$module_dir/ios/T3MirrorRestoreRetry.swift" "$module_dir/tests/ios/main.swift" \
  -o "$output/restore-probe"
"$output/restore-probe"
