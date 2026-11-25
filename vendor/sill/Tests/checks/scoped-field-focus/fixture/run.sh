#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"
scratch="$root/.build/scoped-keyboard-fixture"
mkdir -p "$scratch"
run="$(mktemp -d "$scratch/run.XXXXXX")"
trap 'rm -rf "$run"' EXIT
app="$run/ScopedKeyboardFixture.app"
mkdir -p "$app/Contents/MacOS"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>net.waypair.appshare.scopedkeyboardfixture</string>
<key>CFBundleExecutable</key><string>ScopedKeyboardFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
for name in KeyStrokes ScopedKeyboardDelivery ScopedKeyboardLayout; do
    sed '/^import StreamProtocol$/d' "$root/Sources/SillHost/$name.swift" >"$run/$name.swift"
done
swiftc -whole-module-optimization -package-name sill "$root"/Sources/StreamProtocol/*.swift "$run"/*.swift "$here/Fixture.swift" \
    -o "$app/Contents/MacOS/ScopedKeyboardFixture"
"$app/Contents/MacOS/ScopedKeyboardFixture" --preflight "$run"
open -W -n "$app" --stdout "$run/result" --stderr "$run/stderr" --args --observe "$run" &
launcher=$!
status=0
"$app/Contents/MacOS/ScopedKeyboardFixture" --post "$run" || status=$?
wait "$launcher"
cat "$run/result"
test "$status" -eq 0
grep -qx 'passed=true' "$run/result"
