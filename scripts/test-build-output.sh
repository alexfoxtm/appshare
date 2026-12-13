#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/appshare-output-test.XXXXXXXX")"
fixture_id="$(stat -f '%d:%i' "$fixture")"
source "$root/scripts/build-output.sh"
trap 'build_output_cleanup; [[ -d "$fixture" && "$(stat -f "%d:%i" "$fixture")" == "$fixture_id" ]] && rm -rf "$fixture"' EXIT
export APPSHARE_ARTIFACTS_DIR="$fixture/artifacts" TMPDIR="$fixture"
build_output_begin test
scratch="$build_scratch"
mkdir "$scratch/AppShare.app"
python3 - "$scratch/AppShare.app/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump({'CFBundleIdentifier':'dev.appshare.fixture','CFBundleVersion':'334',
                   'CFBundleShortVersionString':'0.7.0'},f)
PY
printf 'log\n' >"$scratch/build.log"
accept() { [[ "$2" == 334 && "$1" = "$build_output_root"/.pending-test-*/AppShare.app ]]; }
reject() { return 1; }
if build_output_publish "$scratch/AppShare.app" 334 reject "$root"; then exit 1; fi
[[ ! -e "${build_published:-}" ]] && build_output_cleanup
[[ ! -d "$scratch" && -z "$(ls -A "$APPSHARE_ARTIFACTS_DIR")" ]]
build_output_begin test
scratch="$build_scratch"
mkdir "$scratch/AppShare.app"
cat >"$scratch/AppShare.app/Info.plist" <<'PLIST'
<?xml version="1.0"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.appshare.fixture</string><key>CFBundleShortVersionString</key><string>0.7.0</string><key>CFBundleVersion</key><string>334</string></dict></plist>
PLIST
printf 'log\n' >"$scratch/build.log"
build_output_publish "$scratch/AppShare.app" 334 accept "$root" "$scratch/build.log"
[[ -f "${build_published%/*}/receipt.json" && -f "${build_published%/*}/build.log" ]]
build_output_cleanup
[[ ! -d "$scratch" && -f "$build_published/Info.plist" ]]
saved="$build_published"
build_output_begin test
scratch="$build_scratch"
/usr/bin/ditto "$saved" "$scratch/AppShare.app"
collision() {
    local parent="${1%/AppShare.app}"
    target="$build_output_root/${parent##*/.pending-}"
    mkdir "$target"
    printf 'keep me\n' >"$target/existing"
}
if build_output_publish "$scratch/AppShare.app" 334 collision "$root"; then exit 1; fi
[[ -n "$target" && "$(cat "$target/existing")" == 'keep me' && ! -e "$target/AppShare.app" ]]
build_output_cleanup
[[ ! -d "$scratch" && -f "$saved/Info.plist" && -f "$target/existing" ]]
echo 'PASS verifier failure cleanup, receipt and atomic app publication, no-replace collision, preserved existing artifact'
