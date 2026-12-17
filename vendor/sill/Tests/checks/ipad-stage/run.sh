#!/bin/bash
# scripts/stage-ipad-app.sh refuses: the iPhone and iPad are the T3 app, so this repository
# stages no Sill iPad app. This check pins the refusal, its one-line reason and that it writes
# nothing.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
repo_root="$(cd "$root/../.." && pwd)"
err="$out/refusal.err"
store="$out/store"
rm -rf "$store"
status=0
"$repo_root/scripts/stage-ipad-app.sh" --out "$store" >/dev/null 2>"$err" || status=$?
if [ "$status" -ne 2 ]; then
    echo "FAIL: the Sill iPad stage script exited $status, not 2 (refusal)"
    exit 1
fi
if ! grep -q 'the iPhone and iPad are the T3 app' "$err"; then
    echo "FAIL: the refusal does not say the iPhone and iPad are the T3 app: $(cat "$err")"
    exit 1
fi
if [ -e "$store" ]; then
    echo "FAIL: the refusing stage script created $store"
    exit 1
fi
echo "ipad-stage: the Sill iPad stage script refuses; the iPhone and iPad are the T3 app"
