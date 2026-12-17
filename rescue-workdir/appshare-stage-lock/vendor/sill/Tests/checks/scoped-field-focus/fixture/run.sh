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
for name in KeyStrokes ScopedKeyboardDelivery ScopedKeyboardLayout DarkenFacts; do
    sed '/^import StreamProtocol$/d' "$root/Sources/SillHost/$name.swift" >"$run/$name.swift"
done
swiftc -whole-module-optimization -package-name sill "$root"/Sources/StreamProtocol/*.swift "$run"/*.swift "$here/Fixture.swift" \
    -o "$app/Contents/MacOS/ScopedKeyboardFixture"
fixture="$app/Contents/MacOS/ScopedKeyboardFixture"
"$fixture" --preflight "$run"
if [[ "${1:-}" == --suite ]]; then
    shift
    open -W -n "$app" --stdout "$run/result" --stderr "$run/stderr" --args --hold-ordinary "$run" &
    launcher=$!
    status=0
    if "$fixture" --suite-preflight "$run"; then
        "$root/Tests/checks/run-all.sh" "$@" || status=$?
        "$fixture" --suite-preflight "$run" || status=1
    else
        status=1
    fi
    touch "$run/suite-done"
    wait "$launcher"
    cat "$run/result"
    test "$status" -eq 0 && grep -qx 'passed=true' "$run/result"
    exit $?
fi
panel="$run/ScopedKeyboardPanel.app"
mkdir -p "$panel/Contents/MacOS"
cp "$fixture" "$panel/Contents/MacOS/ScopedKeyboardFixture"
sed 's/net.waypair.appshare.scopedkeyboardfixture/net.waypair.appshare.scopedkeyboardpanel/; /CFBundlePackageType/a\
<key>LSUIElement</key><true/>
' "$app/Contents/Info.plist" >"$panel/Contents/Info.plist"
open -W -n "$app" --stdout "$run/result" --stderr "$run/stderr" --args --observe "$run" &
launcher=$!
status=0
"$fixture" --post "$run" || status=$?
wait "$launcher"
cat "$run/result"
if [[ -f "$run/panel-result" ]]; then cat "$run/panel-result"; fi
test "$status" -eq 0
grep -qx 'passed=true' "$run/result"
grep -qx 'panel.passed=true' "$run/panel-result"
