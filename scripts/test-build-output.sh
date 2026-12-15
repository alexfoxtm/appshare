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

# Two publishers forced onto one destination: the first wins, and the second
# fails without replacing it (renamex_np RENAME_EXCL, not check-then-rename).
build_output_begin test
scratch="$build_scratch"
for name in first second; do
    mkdir -p "$scratch/$name/AppShare.app"
    cat >"$scratch/$name/AppShare.app/Info.plist" <<'PLIST'
<?xml version="1.0"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.appshare.fixture</string><key>CFBundleShortVersionString</key><string>0.7.0</string><key>CFBundleVersion</key><string>335</string></dict></plist>
PLIST
    printf '%s\n' "$name" >"$scratch/$name/AppShare.app/publisher"
done
forced="$APPSHARE_ARTIFACTS_DIR/.pending-forced"
mktemp() {
    local arg
    for arg in "$@"; do
        if [[ "$arg" == */.pending-* ]]; then
            mkdir "$forced" 2>/dev/null || true
            printf '%s\n' "$forced"
            return 0
        fi
    done
    command mktemp "$@"
}
accept_collision() { [[ "$2" == 335 ]]; }
build_output_publish "$scratch/first/AppShare.app" 335 accept_collision "$root"
collision_target="$build_published"
[[ "$(cat "$collision_target/publisher")" == first ]]
if build_output_publish "$scratch/second/AppShare.app" 335 accept_collision "$root" 2>"$fixture/collision.err"; then
    echo 'FAIL the second publisher replaced an existing artifact' >&2
    exit 1
fi
grep -q 'Errno 17' "$fixture/collision.err"
[[ "$(cat "$collision_target/publisher")" == first ]]
build_output_cleanup
unset -f mktemp
[[ ! -e "$forced" && "$(cat "$collision_target/publisher")" == first ]]
echo 'PASS failed verifier cleanup; atomic receipt and app publication; scratch deleted; artifact retained; colliding publisher kept the first artifact'
