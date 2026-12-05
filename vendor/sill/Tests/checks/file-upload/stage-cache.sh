#!/bin/bash
# Exercise the real staging and deployment entry points. Only build/signature inputs and the
# staging destination are fixtures. No signing identity, running app or installed path is used.
set -euo pipefail
# A bare `! cmp` cannot fail the script: bash ignores that status under set -e.
require_different() {
    local status=0
    cmp -s "$1" "$2" || status=$?
    if [[ "$status" -eq 0 ]]; then
        printf 'promotion left %s identical to its legacy copy\n' "$1" >&2
        exit 1
    fi
    if [[ "$status" -ne 1 ]]; then
        printf 'could not compare %s with its legacy copy\n' "$1" >&2
        exit 1
    fi
}
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../../../.." && pwd)"
verifier="${1:?pass the built appshare-ipad-refresh CLI}"
stage="${2:-$root/scripts/stage-ipad-app.sh}"
work="$(mktemp -d "${TMPDIR:-/tmp}/appshare-stage-cache.XXXXXX")"
trap 'rm -rf "$work"' EXIT
repo="$work/fixture"
mkdir -p "$repo/scripts" "$work/router" "$work/installed/AppShare.app" "$work/new/AppShare.app"
while read -r path; do
    case "$path" in
        scripts/stage-ipad-app.sh) cp "$stage" "$repo/$path" ;;
        scripts/*|VERSION) cp "$root/$path" "$repo/$path" ;;
        */LICENSE|*.swift) mkdir -p "$repo/$(dirname "$path")"; echo fixture > "$repo/$path" ;;
        *) mkdir -p "$repo/$path"; echo fixture > "$repo/$path/source" ;;
    esac
done < <("$root/scripts/stage-ipad-app.sh" --print-inputs)
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=fixture -c user.email=fixture@invalid commit -qm legacy
git -C "$repo" config user.name "$(git -C "$repo" log -1 --format=%an)"
git -C "$repo" config user.email "$(git -C "$repo" log -1 --format=%ae)"
export FIXTURE="$work" APPSHARE_STAGE_BUILD="$work/build" APPSHARE_STAGE_VERIFY="$verifier"
export APPSHARE_IPAD_STATE_DIR="$work/cli-state"
export APPSHARE_BUILD_STATE_DIR="$work/build-state" APPSHARE_STAGE_TOOLCHAIN=fixture APPSHARE_STAGE_GO=fixture
cat > "$work/build" <<'BUILD'
#!/usr/bin/env python3
import os, pathlib, plistlib, sys
src, products, build = sys.argv[1:]
app = pathlib.Path(products) / 'AppShare.app'
app.mkdir()
def bundle(path, name, identifier, **other):
    info = dict(CFBundleExecutable=name, CFBundleIdentifier=identifier, CFBundleVersion=build,
                CFBundleShortVersionString='0.6.2', CFBundleDisplayName='AppShare',
                AppShareHandoffKeychainGroup='dev.appshare.ipad.handoff', **other)
    (path / 'Info.plist').write_bytes(plistlib.dumps(info))
    exe = path / name
    exe.write_bytes(b'fixture')
    exe.chmod(0o755)
bundle(app, 'AppShare', 'dev.appshare.ipad', AppShareDefaultKeychainGroup='dev.appshare.ipad')
if pathlib.Path(src, 'vendor/sill/iOSClient/has-extension').exists():
    ext = app / 'PlugIns/AppShareShareExtension.appex'
    ext.mkdir(parents=True)
    bundle(ext, 'AppShareShareExtension', 'dev.appshare.ipad.share', CFBundlePackageType='XPC!',
           NSExtension={'NSExtensionPointIdentifier':'com.apple.share-services'})
    (ext / 'PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({}))
BUILD
chmod +x "$work/build"
"$repo/scripts/stage-ipad-app.sh" --out "$work/cache" >/dev/null 2>"$work/legacy.log"
"$verifier" verify "$work/cache/AppShare.ipa" >/dev/null
cp "$work/cache/AppShare.ipa" "$work/legacy.ipa"
cp "$work/cache/AppShare.ipa.stamp" "$work/legacy.stamp"
touch "$repo/vendor/sill/iOSClient/has-extension"
git -C "$repo" add .
git -C "$repo" commit -qm extension
cp "$root/scripts/"{deploy-mac-app,mac-signing}.sh "$work/router/"
cat > "$work/router/stage-ipad-app.sh" <<'STAGE'
#!/bin/bash
exec "$FIXTURE/fixture/scripts/stage-ipad-app.sh" --out "$FIXTURE/cache"
STAGE
cat > "$work/router/check-mac-signature.sh" <<'CHECK'
#!/bin/bash
test -f "$1/marker"
CHECK
chmod +x "$work/router/"*.sh
echo incumbent > "$work/installed/AppShare.app/marker"
echo candidate > "$work/new/AppShare.app/marker"
"$work/router/deploy-mac-app.sh" --dest "$work/installed" --no-quit --no-launch "$work/new/AppShare.app" >"$work/deploy.log" 2>&1
"$verifier" verify "$work/cache/AppShare.ipa" >/dev/null
grep -q '"shareExtension":true' <<<"$("$verifier" verify "$work/cache/AppShare.ipa")"
require_different "$work/cache/AppShare.ipa" "$work/legacy.ipa"
require_different "$work/cache/AppShare.ipa.stamp" "$work/legacy.stamp"
grep -qx 'shareExtension=true' "$work/cache/AppShare.ipa.stamp"
/usr/bin/unzip -p "$work/cache/AppShare.ipa" Payload/AppShare.app/PlugIns/AppShareShareExtension.appex/AppShareShareExtension >/dev/null
test "$(cat "$work/installed/AppShare.app/marker")" = candidate
complete_ipa="$(shasum -a 256 < "$work/cache/AppShare.ipa")"
complete_stamp="$(shasum -a 256 < "$work/cache/AppShare.ipa.stamp")"
git -C "$repo" rm -q vendor/sill/iOSClient/has-extension
git -C "$repo" commit -qm 'app only'
installed_before="$(cat "$work/installed/AppShare.app/marker")"
echo replacement > "$work/new/AppShare.app/marker"
test "$installed_before" != "$(cat "$work/new/AppShare.app/marker")"
rc=0
"$work/router/deploy-mac-app.sh" --dest "$work/installed" --no-quit --no-launch "$work/new/AppShare.app" >"$work/downgrade.log" 2>&1 || rc=$?
test "$rc" != 0
grep -Fq 'the staged iPad app would lose its Share extension' "$work/downgrade.log"
test "$(shasum -a 256 < "$work/cache/AppShare.ipa")" = "$complete_ipa"
test "$(shasum -a 256 < "$work/cache/AppShare.ipa.stamp")" = "$complete_stamp"
test "$(cat "$work/installed/AppShare.app/marker")" = "$installed_before"
test ! -e "$work/installed/.AppShare-deploy"
echo 'PASS an extension stages; an app-only downgrade is refused and the complete package stays'
