#!/bin/bash
# ScopedRevealScroller (the AXScrollToVisible fallback of continuous scroll) against fixture.html in a Chrome started
# with a throwaway profile, with renderer accessibility on, then closed. Needs Google Chrome and this terminal's
# Accessibility permission; touches no other app or window.
#   Tests/revealrig/run.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/.build/revealrig"
mkdir -p "$out"
profile="$(mktemp -d "${TMPDIR:-/tmp}/revealrig.XXXXXX")"
# ScopedAXAccess lives in ScopedAXActions.swift beside host types the rig cannot compile: take the struct alone.
awk '/^struct ScopedAXAccess \{/,/^\}/' "$root/Sources/SillHost/ScopedAXActions.swift" > "$out/ScopedAXAccess.swift"
sed -i '' '1i\
import ApplicationServices\
import Foundation
' "$out/ScopedAXAccess.swift"
swiftc -O "$here/main.swift" "$out/ScopedAXAccess.swift" "$root/Sources/SillHost/ScopedAXPath.swift" \
    "$root/Sources/SillHost/ScopedRevealScroll.swift" "$root/Sources/SillHost/ScopedRevealScroller.swift" -o "$out/rig"
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir="$profile" \
    --force-renderer-accessibility --no-first-run --no-default-browser-check --window-size=1000,800 \
    --window-position=200,120 --app="file://$here/fixture.html" >/dev/null 2>&1 &
chrome=$!
trap 'kill $chrome 2>/dev/null || true; wait $chrome 2>/dev/null || true; rm -rf "$profile"' EXIT
sleep 4
"$out/rig" "$chrome"
