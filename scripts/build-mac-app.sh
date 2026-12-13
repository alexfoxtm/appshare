#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$root/vendor/sill"
source "$root/scripts/mac-signing.sh"
mac_resolve_identity
version="$(cat "$root/VERSION")"

# shellcheck source=scripts/build-output.sh
source "$root/scripts/build-output.sh"
build_output_begin mac
stage="$build_scratch"
trap build_output_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

galaxy_apk="${APPSHARE_GALAXY_APK:-}"
if [[ -n "$galaxy_apk" ]]; then
    galaxy_build="${APPSHARE_GALAXY_BUILD:?Set APPSHARE_GALAXY_BUILD to the APK build number}"
    [[ -f "$galaxy_apk" ]] || { printf 'Galaxy APK must be a file\n' >&2; exit 1; }
    # The bounded private snapshot becomes the resource sealed by Mac signing.
    set -- --apk "$galaxy_apk" --android-build "$galaxy_build" --verify-signed-galaxy-apk \
        --write-verified-galaxy-apk "$stage/AppShare.apk"
    if [[ -n "${APPSHARE_AAPT2:-}" ]]; then
        set -- "$@" --aapt2 "$APPSHARE_AAPT2"
    fi
    python3 "$root/scripts/check-product-artifacts.py" "$@" >&2
fi

build_number="$(python3 "$root/scripts/next-build-number.py" mac)"
printf 'Building AppShare Mac %s (%s)\n' "$version" "$build_number" >&2
"$root/network/build.sh" apple >&2
swift build --package-path "$source_dir" --scratch-path "$stage/swiftpm" -c release --product SillMenuBar >"$stage/SillMenuBar.log" 2>&1 || { tail -n 80 "$stage/SillMenuBar.log" >&2; exit 1; }
swift build --package-path "$source_dir" --scratch-path "$stage/swiftpm" -c release --product SignInVerifierHelper >"$stage/SignInVerifierHelper.log" 2>&1 || { tail -n 80 "$stage/SignInVerifierHelper.log" >&2; exit 1; }
bin="$(swift build --package-path "$source_dir" --scratch-path "$stage/swiftpm" -c release --show-bin-path)"

app="$stage/AppShare.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
executable="$app/Contents/MacOS/AppShare"
# Record the current SDK as the upstream builder does so AppKit can use its current appearance.
minos="$(xcrun vtool -show-build "$bin/SillMenuBar" | awk '$1 == "minos" && !found {print $2; found = 1}')"
xcrun vtool -set-build-version macos "${minos:?Missing macOS deployment target}" \
    "$(xcrun --sdk macosx --show-sdk-version)" -output "$executable" "$bin/SillMenuBar"
chmod 755 "$executable"

plist="$app/Contents/Info.plist"
cp "$source_dir/Packaging/Info.plist" "$plist"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    plutil -replace "$key" -string AppShare "$plist"
done
plutil -replace CFBundleIdentifier -string "$mac_bundle_id" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build_number" "$plist"
plutil -replace NSHumanReadableCopyright -string "AppShare is free and open source." "$plist"
plutil -replace CFBundleIconFile -string AppIcon.icns "$plist"
plutil -remove CFBundleIconName "$plist"
plutil -replace NSBonjourServices -json '["_appshare._tcp"]' "$plist"
plutil -replace NSLocalNetworkUsageDescription -string \
    "AppShare makes this Mac visible to paired devices on the local network so they can find and stream a shared window." "$plist"
plutil -insert NSAppleEventsUsageDescription -string \
    "AppShare uses Automation to direct approved input to the selected iTerm2 session." "$plist"

icon="$stage/AppIcon.png"
iconset="$stage/AppIcon.iconset"
sips -s format png -z 1024 1024 "$root/assets/icon.svg" --out "$icon" >/dev/null
mkdir "$iconset"
for size in 16 32 128 256 512; do
    pixels=$((size * 2))
    sips -z "$size" "$size" "$icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$pixels" "$pixels" "$icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$iconset"
cp "$root/assets/icons/network.svg" "$app/Contents/Resources/AppShareNetwork.svg"

mkdir -p "$app/Contents/Resources/ThirdPartyNotices"
cp "$source_dir/LICENSE" "$app/Contents/Resources/ThirdPartyNotices/Upstream-LICENSE.txt"
cp -R "$bin/AppShare_AppShareNetwork.bundle" "$app/Contents/Resources/"
if [[ -n "$galaxy_apk" ]]; then
    mkdir "$app/Contents/Resources/Galaxy"
    mv "$stage/AppShare.apk" "$app/Contents/Resources/Galaxy/AppShare.apk"
fi
# The on-demand sign-in verifier daemon, signed here; the app's signature below seals it.
"$root/scripts/embed-signin-verifier.sh" "$app" "$bin/SignInVerifierHelper"
entitlements="$stage/AppShareDevelopment.entitlements"
mac_sign_app "$app" "$entitlements"
"$root/scripts/check-mac-signature.sh" "$app"
verify_published_mac() {
    "$root/scripts/check-mac-signature.sh" "$1" &&
        python3 "$root/scripts/check-product-artifacts.py" --mac "$1" --mac-build "$2" >&2
}
build_output_publish "$app" "$build_number" verify_published_mac "$root" \
    "$stage/SillMenuBar.log" "$stage/SignInVerifierHelper.log" \
    "$bin/SillMenuBar.dSYM" "$bin/SignInVerifierHelper.dSYM"
printf '%s\n' "$build_published"
