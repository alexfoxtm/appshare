#!/bin/bash
# Deploy fixture: the previous bundle is retained before the swap, and a
# retention failure leaves the installed app unchanged.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source_app="${APPSHARE_FIXTURE_APP:-/Applications/AppShare.app}"
if [[ ! -d "$source_app" ]]; then
    echo 'SKIP deploy fixture: no signed AppShare.app to copy'
    exit 0
fi
if ! "$root/scripts/check-mac-signature.sh" "$source_app" >/dev/null 2>&1; then
    echo 'SKIP deploy fixture: the source app does not pass the Mac signature check'
    exit 0
fi
fixture="$(mktemp -d "${TMPDIR:-/tmp}/appshare-deploy-test.XXXXXXXX")"
fixture_id="$(stat -f '%d:%i' "$fixture")"
trap '[[ -d "$fixture" && "$(stat -f "%d:%i" "$fixture")" == "$fixture_id" ]] && rm -rf "$fixture"' EXIT

dest="$fixture/Applications"
new="$fixture/build/AppShare.app"
mkdir -p "$dest" "$fixture/build" "$fixture/tmp" "$fixture/artifacts"
/usr/bin/ditto "$source_app" "$new"
/usr/bin/ditto "$source_app" "$dest/AppShare.app"
printf 'previous\n' >"$dest/AppShare.app/retained-marker"
installed_build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$dest/AppShare.app/Contents/Info.plist")"
installed_receipt() {
    /usr/bin/python3 "$root/scripts/build-output-receipt.py" "$dest/AppShare.app" "$root" fixture "$installed_build"
}

run_deploy() {
    APPSHARE_ARTIFACTS_DIR="$1" TMPDIR="$fixture/tmp" \
        "$root/scripts/deploy-mac-app.sh" --dest "$dest" --no-quit --no-launch --host-only "$new"
}

# Unusable rollback storage must stop the deploy before the swap.
before="$(installed_receipt)"
if run_deploy relative-artifacts >"$fixture/fail.out" 2>"$fixture/fail.err"; then
    echo 'FAIL deploy succeeded with unusable rollback storage' >&2
    exit 1
fi
grep -q 'Unable to prepare rollback storage' "$fixture/fail.err"
[[ "$(installed_receipt)" = "$before" ]]
[[ -f "$dest/AppShare.app/retained-marker" && ! -e "$dest/.AppShare-deploy" ]]

# A successful deploy swaps the app and keeps the previous bundle as a
# verified artifact.
run_deploy "$fixture/artifacts" >"$fixture/ok.out" 2>"$fixture/ok.err"
grep -q 'previous bundle retained at' "$fixture/ok.err"
[[ ! -e "$dest/AppShare.app/retained-marker" ]]
retained="$(find "$fixture/artifacts" -maxdepth 3 -type d -name AppShare.app | head -1)"
[[ -n "$retained" && -f "$retained/retained-marker" && -f "${retained%/*}/receipt.json" ]]
echo 'PASS retention precedes the swap; failure kept the installed app; success retained the previous bundle'
