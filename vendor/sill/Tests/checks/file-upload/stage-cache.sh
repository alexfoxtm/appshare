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
# Every entry: relative path, type, mode, symlink target, regular-file hash, and the first
# path that shares its inode. A later tree has to match the whole record.
snapshot_bundle() {
    python3 - "$1" <<'PY'
import hashlib, os, stat, sys
root = os.path.abspath(sys.argv[1])
paths = [root]
for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
    for name in list(dirnames):
        path = os.path.join(dirpath, name)
        paths.append(path)
        if os.path.islink(path):
            dirnames.remove(name)
    for name in filenames:
        paths.append(os.path.join(dirpath, name))
listed = []
for path in paths:
    rel = "." if os.path.abspath(path) == root else os.path.relpath(path, root)
    listed.append((rel, path))
listed.sort()
groups = {}
for rel, path in listed:
    st = os.lstat(path)
    groups.setdefault((st.st_dev, st.st_ino), []).append(rel)
same = {rel: min(names) for names in groups.values() for rel in names}
for rel, path in listed:
    st = os.lstat(path)
    # All permission bits (set-user-ID, set-group-ID, sticky). The file type stays in `kind`.
    mode = format(stat.S_IMODE(st.st_mode), "04o")
    if stat.S_ISLNK(st.st_mode):
        kind, target, digest = "symlink", os.readlink(path), "-"
    elif stat.S_ISDIR(st.st_mode):
        kind, target, digest = "dir", "-", "-"
    elif stat.S_ISREG(st.st_mode):
        kind, target = "file", "-"
        digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    else:
        kind, target, digest = "other", "-", "-"
    sys.stdout.write("%s\t%s\t%s\t%s\t%s\t%s\n" % (rel, kind, mode, target, digest, same[rel]))
PY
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
fill_app() {
    local app="$1" label="$2"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    printf '%s\n' "$label" > "$app/marker"
    printf '%s\n' "$label" > "$app/Contents/Info.plist"
    printf '%s\n' "$label" > "$app/Contents/Resources/payload"
    printf '%s\n' "$label" > "$app/Contents/MacOS/AppShare"
    chmod 0755 "$app" "$app/Contents" "$app/Contents/MacOS" "$app/Contents/Resources"
    chmod 0644 "$app/marker" "$app/Contents/Info.plist" "$app/Contents/Resources/payload"
    chmod 0755 "$app/Contents/MacOS/AppShare"
}
fill_app "$work/installed/AppShare.app" incumbent
fill_app "$work/new/AppShare.app" candidate
"$work/router/deploy-mac-app.sh" --dest "$work/installed" --no-quit --no-launch "$work/new/AppShare.app" >"$work/deploy.log" 2>&1
"$verifier" verify "$work/cache/AppShare.ipa" >/dev/null
grep -q '"shareExtension":true' <<<"$("$verifier" verify "$work/cache/AppShare.ipa")"
require_different "$work/cache/AppShare.ipa" "$work/legacy.ipa"
require_different "$work/cache/AppShare.ipa.stamp" "$work/legacy.stamp"
grep -qx 'shareExtension=true' "$work/cache/AppShare.ipa.stamp"
/usr/bin/unzip -p "$work/cache/AppShare.ipa" Payload/AppShare.app/PlugIns/AppShareShareExtension.appex/AppShareShareExtension >/dev/null
test "$(cat "$work/installed/AppShare.app/marker")" = candidate
test "$(cat "$work/installed/AppShare.app/Contents/Resources/payload")" = candidate
test "$(cat "$work/installed/AppShare.app/Contents/MacOS/AppShare")" = candidate
complete_ipa="$(shasum -a 256 < "$work/cache/AppShare.ipa")"
complete_stamp="$(shasum -a 256 < "$work/cache/AppShare.ipa.stamp")"
git -C "$repo" rm -q vendor/sill/iOSClient/has-extension
git -C "$repo" commit -qm 'app only'
installed_before="$(cat "$work/installed/AppShare.app/marker")"
fill_app "$work/new/AppShare.app" replacement
test "$installed_before" != "$(cat "$work/new/AppShare.app/marker")"
test "$(cat "$work/installed/AppShare.app/Contents/Resources/payload")" != "$(cat "$work/new/AppShare.app/Contents/Resources/payload")"
test "$(cat "$work/installed/AppShare.app/Contents/MacOS/AppShare")" != "$(cat "$work/new/AppShare.app/Contents/MacOS/AppShare")"
snapshot_bundle "$work/installed/AppShare.app" >"$work/bundle.before"
rc=0
"$work/router/deploy-mac-app.sh" --dest "$work/installed" --no-quit --no-launch "$work/new/AppShare.app" >"$work/downgrade.log" 2>&1 || rc=$?
test "$rc" != 0
grep -Fq 'the staged iPad app would lose its Share extension' "$work/downgrade.log"
test "$(shasum -a 256 < "$work/cache/AppShare.ipa")" = "$complete_ipa"
test "$(shasum -a 256 < "$work/cache/AppShare.ipa.stamp")" = "$complete_stamp"
test "$(cat "$work/installed/AppShare.app/marker")" = "$installed_before"
snapshot_bundle "$work/installed/AppShare.app" >"$work/bundle.after"
if ! cmp -s "$work/bundle.before" "$work/bundle.after"; then
    printf 'refused deploy changed the installed bundle\n' >&2
    diff -u "$work/bundle.before" "$work/bundle.after" >&2 || true
    exit 1
fi
test ! -e "$work/installed/.AppShare-deploy"
echo 'PASS an extension stages; an app-only downgrade is refused and the complete package stays'
