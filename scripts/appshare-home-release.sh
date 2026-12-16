#!/bin/bash
# AppShare Home release entry: only local unsigned output; no installation or CI.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd -P)"
die() { printf 'AppShare Home: %s\n' "$*" >&2; exit 1; }
usage() {
    printf 'Usage: %s {ios|android} {--plan|--preflight|--build} FULL_REVIEWED_COMMIT RESERVED_BUILD\n' "${0##*/}"
    printf 'Set APPSHARE_ENGINE to the verified dependency directory outside scratch. Run --preflight first.\n'
    printf 'Optionally set APPSHARE_VERSION_MATRIX to a release metadata JSON to gate --preflight on the dry-run version matrix.\n'
}
if [[ "${1:-}" == --help ]]; then usage; exit 0; fi
if [[ "$#" != 4 ]]; then usage >&2; exit 2; fi
platform="$1"; action="$2"; rev="$3"; number="$4"
[[ "$platform" == ios || "$platform" == android ]] || die "unknown platform: $platform"
[[ "$action" == --plan || "$action" == --preflight || "$action" == --build ]] || die "unknown action: $action"
[[ "$rev" =~ ^[0-9a-f]{40}$ && "$number" =~ ^[1-9][0-9]{0,8}$ ]] || die "use the exact reviewed commit and an already-reserved build number"
export GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0
git() { /usr/bin/git --no-optional-locks -C "$root" "$@"; }
[[ "$(git rev-parse "$rev^{commit}")" == "$rev" ]] || die "source is not a local commit"
tree="$(git rev-parse "$rev^{tree}")"
lock_hash="$(git show "$rev:pnpm-lock.yaml" | shasum -a 256 | cut -d' ' -f1)"
expected_node="$(git show "$rev:package.json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["engines"]["node"])')"
expected_pnpm="$(git show "$rev:package.json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["packageManager"].split("@",1)[1])')"
printf 'AppShare Home %s unsigned; commit=%s tree=%s build=%s lock=%s\n' "$platform" "$rev" "$tree" "$number" "$lock_hash"
printf 'Toolchain inputs: Node %s, pnpm %s, platform-specific pinned native dependencies.\n' "$expected_node" "$expected_pnpm"
if [[ "$action" == --plan ]]; then
    printf 'Plan only: no compilation, export, installation, signing or publication.\n'
    exit 0
fi
# Optional dry-run version matrix: metadata only, and only for --preflight.
# The checker never reserves a version or touches an artifact.
if [[ "$action" == --preflight && -n "${APPSHARE_VERSION_MATRIX:-}" ]]; then
    matrix_checker="$root/scripts/check-release-version-matrix.py"
    if [[ "$APPSHARE_VERSION_MATRIX" != /* || ! -f "$APPSHARE_VERSION_MATRIX" ]]; then
        die "APPSHARE_VERSION_MATRIX must be an absolute path to a metadata JSON file"
    fi
    if [[ ! -f "$matrix_checker" || -L "$matrix_checker" ]]; then
        die "version matrix checker is missing: scripts/check-release-version-matrix.py"
    fi
    if ! python3 "$matrix_checker" "$APPSHARE_VERSION_MATRIX"; then
        die "version matrix gate failed; no export or build started"
    fi
fi
bad=0
actual_node="$(node --version 2>/dev/null || true)"
if [[ "$actual_node" != "v$expected_node" ]]; then printf 'Need Node v%s (found %s)\n' "$expected_node" "${actual_node:-none}" >&2; bad=1; fi
# Probe the preinstalled command outside this workspace, never Corepack/pnpm's
# project-driven toolchain bootstrap or dependency-policy hook at preflight.
actual_pnpm="$(cd / && COREPACK_ENABLE_NETWORK=0 npm_config_manage_package_manager_versions=false pnpm --version 2>/dev/null || true)"
if [[ "$actual_pnpm" != "$expected_pnpm" ]]; then printf 'Need pnpm %s (found %s)\n' "$expected_pnpm" "${actual_pnpm:-none}" >&2; bad=1; fi
vp_bin="${APPSHARE_VP:-$root/node_modules/.bin/vp}"
if [[ ! -x "$vp_bin" ]]; then printf 'Need an executable Vite+ binary; set APPSHARE_VP\n' >&2; bad=1; fi
engine="${APPSHARE_ENGINE:-}"
slice=$platform
[[ "$platform" != ios ]] || slice=apple
if [[ "$engine" != /* || ! -d "$engine/$slice" || -L "$engine/$slice" ]]; then
    printf 'Need verified APPSHARE_ENGINE platform inputs\n' >&2; bad=1
fi
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
case "$platform" in
    android)
        if ! java_home="$(/usr/libexec/java_home -v 17 2>/dev/null)"; then printf 'Need JDK 17\n' >&2; bad=1; fi
        for f in "$sdk/build-tools/37.0.0/aapt2" "$sdk/platforms/android-36/android.jar" "$sdk/ndk/29.0.14206865/source.properties" "$sdk/cmake/3.22.1/bin/cmake"; do
            if [[ ! -f "$f" ]]; then printf 'Need Android SDK input %s\n' "${f#"$sdk/"}" >&2; bad=1; fi
        done
        ;;
    ios)
        if [[ "${APPSHARE_OFFLINE:-0}" == 1 ]]; then
            printf 'CocoaPods deployment may fetch dependencies: this entry does not claim an offline iOS build.\n' >&2; bad=1
        fi
        if ! command -v pod >/dev/null || ! /usr/bin/xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
            printf 'Need CocoaPods and the active iPhoneOS SDK.\n' >&2; bad=1
        fi
        if [[ ! "${APPSHARE_POD_LOCK_SHA256:-}" =~ ^[a-f0-9]{64}$ ||
              "${APPSHARE_POD_LOCK:-}" != /* || ! -f "$APPSHARE_POD_LOCK" || -L "$APPSHARE_POD_LOCK" ]]; then
            printf 'Need an approved Podfile.lock and its SHA-256 (APPSHARE_POD_LOCK, APPSHARE_POD_LOCK_SHA256).\n' >&2; bad=1
        elif [[ "$(shasum -a 256 "$APPSHARE_POD_LOCK" | cut -d' ' -f1)" != "$APPSHARE_POD_LOCK_SHA256" ]]; then
            printf 'Approved Podfile.lock hash mismatch.\n' >&2; bad=1
        fi
        ;;
esac
(( bad == 0 )) || die "no export or build started"
if [[ "$action" == --preflight ]]; then printf 'Local prerequisites found; full package and device validation not run.\n'; exit 0; fi

artifacts="${APPSHARE_ARTIFACTS_DIR:-$HOME/Library/Application Support/AppShare/artifacts}"
[[ "$artifacts" == /* && "$artifacts" != / && ! -L "$artifacts" ]] || die "invalid artifacts directory"
mkdir -p "$artifacts"
artifacts="$(cd "$artifacts" && pwd -P)"
[[ "$artifacts" != "$HOME/orca/tmp" && "$artifacts" != "$HOME/orca/tmp/"* ]] || die "artifact directory must be outside Orca scratch"
exported="$("$root/scripts/appshare-home-export.sh" "$rev")"
work="${exported%/source}"
owned="$(stat -f '%d:%i' "$work")"
pending=""
finished=0
cleanup() {
    local status=$?
    if [[ "$finished" == 0 && -n "$pending" && -d "$pending" && ! -L "$pending" &&
          "$(stat -f '%d:%i' "$pending")" == "$pending_id" ]]; then
        # Preserve logs only on failure. There is no installable product here.
        rm -rf "$pending/AppShare.app"
        rm -f "$pending/AppShare.apk" "$pending/receipt.json"
        rm -rf "$pending/symbols"
        printf 'Build diagnostics: %s\n' "$pending" >&2
    fi
    if [[ "$work" == */appshare-home.???????? && -d "$work" && ! -L "$work" &&
          "$(stat -f '%d:%i' "$work")" == "$owned" ]]; then
        rm -rf "$work"
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
pending="$(mktemp -d "$artifacts/.pending-home-$platform-$number.XXXXXXXX")"
pending_id="$(stat -f '%d:%i' "$pending")"

cd "$exported"
export APP_VARIANT=production NODE_ENV=production APPSHARE_HOME_PAIRING=1
export BROWSERSLIST_ROOT_PATH="$exported" EXPO_NO_DOTENV=1 EXPO_NO_TELEMETRY=1
unset T3CODE_IOS_PERSONAL_TEAM T3CODE_IOS_PERSONAL_TEAM_BUNDLE_ID
offline=()
if [[ "${APPSHARE_OFFLINE:-0}" == 1 ]]; then offline+=(--offline); fi
"$vp_bin" install --frozen-lockfile ${offline[@]+"${offline[@]}"} >"$pending/dependencies.log" 2>&1
cmp pnpm-lock.yaml ../source.lock
python3 "$root/scripts/appshare-home-verify-patches.py" pnpm-lock.yaml node_modules/.pnpm/lock.yaml
case "$platform" in
    android)
        export APPSHARE_HOME_MIRROR=1 APPSHARE_NETWORK_LIBS_MODE=required APPSHARE_NETWORK_LIBS="$engine/android"
        export JAVA_HOME="$java_home" ANDROID_HOME="$sdk" ANDROID_SDK_ROOT="$sdk"
        (cd "$APPSHARE_NETWORK_LIBS"; shasum -a 256 -c "$exported/apps/mobile/modules/appshare-network/android/network-libs.sha256") >"$pending/network.log"
        mkdir -p native/libghostty-vt/include
        cp -R apps/mobile/modules/t3-terminal/Vendor/libghostty-vt/ghostty-vt.xcframework/ios-arm64/Headers/ghostty native/libghostty-vt/include/
        cd apps/mobile
        node ./node_modules/expo/bin/cli prebuild --clean --no-install --platform android >"$pending/prebuild.log" 2>&1
        # Expo's Android template writes app/debug.keystore. Park it in the
        # disposable export root so the unsigned Release build carries no
        # signing template; the post-build check below still requires app/ clean.
        if [[ -e android/app/debug.keystore || -L android/app/debug.keystore ]]; then
            [[ -f android/app/debug.keystore && ! -L android/app/debug.keystore ]] ||
                die "unexpected debug keystore template"
            mv android/app/debug.keystore "$work/prebuild-debug.keystore"
        fi
        python3 "$root/scripts/appshare-home-package-input.py" android "$number" --generated-checkout "$exported"
        cd android
        ./gradlew :app:assembleRelease --no-daemon --no-configuration-cache ${offline[@]+"${offline[@]}"} \
            -PreactNativeArchitectures=arm64-v8a -PappshareNetworkLibs=required \
            '-Pandroid.packagingOptions.doNotStrip=**/libappshare_net.so' >"$pending/build.log" 2>&1
        [[ ! -e app/debug.keystore ]] || die "unexpected debug keystore"
        cp -p app/build/outputs/apk/release/app-release-unsigned.apk "$pending/AppShare.apk"
        cp -p app/build/outputs/mapping/release/mapping.txt "$pending/mapping.txt"
        cp -p app/build/generated/sourcemaps/react/release/index.android.bundle.map "$pending/index.android.bundle.map"
        "$sdk/build-tools/37.0.0/aapt2" dump badging "$pending/AppShare.apk" >"$pending/badging.txt"
        grep -Eq "^package: name='dev.appshare.android.debug' versionCode='$number' " "$pending/badging.txt"
        ;;
    ios)
        cd apps/mobile
        ./modules/appshare-network/ios/provision-network-artifact.sh "$engine/apple" >"$pending/network.log" 2>&1
        node ./node_modules/expo/bin/cli prebuild --clean --no-install --platform ios >"$pending/prebuild.log" 2>&1
        cd ios
        cp -p "$APPSHARE_POD_LOCK" Podfile.lock
        pod install --deployment >"$pending/pods.log" 2>&1
        cmp Podfile.lock "$APPSHARE_POD_LOCK"
        python3 "$root/scripts/appshare-home-package-input.py" ios "$number" --generated-checkout "$exported"
        /usr/bin/xcodebuild -workspace AppShare.xcworkspace -scheme AppShare -configuration Release -sdk iphoneos \
            -destination 'generic/platform=iOS' -derivedDataPath "$work/derived" ARCHS=arm64 \
            CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build >"$pending/build.log" 2>&1
        /usr/bin/ditto "$work/derived/Build/Products/Release-iphoneos/AppShare.app" "$pending/AppShare.app"
        mkdir "$pending/symbols"
        for item in "$work/derived/Build/Products/Release-iphoneos/"*.dSYM; do
            [[ ! -d "$item" ]] || /usr/bin/ditto "$item" "$pending/symbols/${item##*/}"
        done
        ;;
esac
python3 "$root/scripts/appshare-home-receipt.py" "$platform" "$rev" "$tree" "$number" "$lock_hash" "$pending" "$engine" >"$pending/receipt.json"
destination="$artifacts/${pending##*/.pending-}"
python3 - "$pending" "$destination" <<'PY'
import os,sys
if os.path.lexists(sys.argv[2]): raise SystemExit('artifact destination collision')
os.rename(sys.argv[1],sys.argv[2])
PY
finished=1
printf 'Unsigned build staged at %s; sign and qualify separately.\n' "$destination"
