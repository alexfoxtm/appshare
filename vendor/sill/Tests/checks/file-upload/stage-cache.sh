#!/bin/bash
# Exercise the real staging and deployment entry points. Only build/signature inputs and the
# staging destination are fixtures. No signing identity, running app or installed path is used.
set -euo pipefail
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
                CFBundleShortVersionString='0.6.2', CFBundleDisplayName='AppShare', **other)
    (path / 'Info.plist').write_bytes(plistlib.dumps(info))
    exe = path / name
    exe.write_bytes(b'fixture')
    exe.chmod(0o755)
bundle(app, 'AppShare', 'dev.appshare.ipad')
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
git -C "$repo" -c user.name=fixture -c user.email=fixture@invalid commit -qm extension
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
rc=0
"$work/router/deploy-mac-app.sh" --dest "$work/installed" --no-quit --no-launch "$work/new/AppShare.app" >"$work/deploy.log" 2>&1 || rc=$?
if [[ "$rc" == 0 ]]; then
    "$verifier" verify "$work/cache/AppShare.ipa" >/dev/null
    ! cmp -s "$work/cache/AppShare.ipa" "$work/legacy.ipa" || exit 1
    ! cmp -s "$work/cache/AppShare.ipa.stamp" "$work/legacy.stamp" || exit 1
    test "$(cat "$work/installed/AppShare.app/marker")" = candidate
    echo 'FAIL inventory accepted the extension, deployment replaced the cached IPA, stamp and Mac fixture'
    exit 1
fi
grep -Fq 'Share extension needs a second provisioning profile' "$work/deploy.log"
cmp "$work/cache/AppShare.ipa" "$work/legacy.ipa"
cmp "$work/cache/AppShare.ipa.stamp" "$work/legacy.stamp"
test "$(cat "$work/installed/AppShare.app/marker")" = incumbent
test ! -e "$work/installed/.AppShare-deploy"
echo 'PASS staging held before promotion; incumbent IPA and stamp byte-identical, Mac fixture untouched'
