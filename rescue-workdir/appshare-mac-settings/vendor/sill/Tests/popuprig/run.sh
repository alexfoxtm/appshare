#!/bin/bash
# Pointerdown menu in a throwaway Chrome profile. Does not touch Claude Desktop or any other profile.
#   Tests/popuprig/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$HOME/orca/tmp/popuprig-build"
mkdir -p "$out"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [[ ! -x "$chrome" ]]; then
    echo "FAIL Google Chrome is not installed at $chrome" >&2
    exit 1
fi
swiftc -O "$here/main.swift" "$root/Sources/SillHost/ScopedPopupClick.swift" \
    "$root/Sources/SillHost/ScopedAXPath.swift" "$root/Sources/SillHost/ScopedWheelScroll.swift" \
    "$root/Sources/SillHost/DarkenFacts.swift" -o "$out/rig"
profile="$HOME/orca/tmp/popuprig-profile-$$"
rm -rf "$profile"
mkdir -p "$profile"
"$chrome" --user-data-dir="$profile" --force-renderer-accessibility --no-first-run \
    --no-default-browser-check --disable-sync --use-mock-keychain --disable-extensions \
    --window-size=900,700 --window-position=80,80 \
    --app="file://$here/fixture.html" >"$HOME/orca/tmp/popuprig-chrome.log" 2>&1 &
chrome_pid=$!
cleanup() {
    kill "$chrome_pid" 2>/dev/null || true
    pkill -P "$chrome_pid" 2>/dev/null || true
    pkill -f "user-data-dir=$profile" 2>/dev/null || true
    wait "$chrome_pid" 2>/dev/null || true
    rm -rf "$profile"
}
trap cleanup EXIT
sleep 1
"$out/rig" "$chrome_pid"
