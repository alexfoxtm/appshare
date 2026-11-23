#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$root/vendor/sill"
bundle_id=dev.appshare.mac
sign_identity="${APPSHARE_MAC_SIGN_IDENTITY:--}"
sign_options=()
if [[ -n "${APPSHARE_MAC_SIGN_IDENTITY:-}" ]]; then
    if [[ ! "$sign_identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo 'APPSHARE_MAC_SIGN_IDENTITY must be the 40-digit fingerprint of an Apple Development identity.' >&2
        exit 2
    fi
    if ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/awk -v fingerprint="$sign_identity" '
        toupper($2) == toupper(fingerprint) && $0 ~ /"Apple Development: / { found=1 }
        END { exit !found }
    '; then
        echo 'The selected Apple Development signing identity is unavailable or invalid.' >&2
        exit 2
    fi
fi
scratch_root="$HOME/orca/tmp"
mkdir -p "$scratch_root"
stage="$scratch_root/appshare-mac-build"
rm -rf "$stage/AppShare.app" "$stage/iconset" "$stage/AppIcon.iconset" "$stage/AppIcon.png" "$stage/AppShareDevelopment.entitlements"
mkdir -p "$stage"
trap 'rm -rf "$stage/AppIcon.iconset" "$stage/AppIcon.png" "$stage/AppShareDevelopment.entitlements"' EXIT

"$root/network/build.sh" apple
swift build --package-path "$source_dir" --scratch-path "$stage/swiftpm" -c release --product SillMenuBar >&2
swift build --package-path "$source_dir" --scratch-path "$stage/swiftpm" -c release --product SignInVerifierHelper >&2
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
plutil -replace CFBundleIdentifier -string "$bundle_id" "$plist"
plutil -replace CFBundleShortVersionString -string "$(cat "$root/VERSION")" "$plist"
plutil -replace CFBundleVersion -string 42 "$plist"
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
# The on-demand sign-in verifier daemon, signed here; the app's signature below seals it.
"$root/scripts/embed-signin-verifier.sh" "$app" "$bin/SignInVerifierHelper" "$sign_identity"

# Use the hardened runtime for an explicitly selected Apple Development identity.
if [[ "$sign_identity" != - ]]; then
    verifier_id=dev.appshare.mac.signin-verifier
    verifier="$app/Contents/Library/HelperTools/$verifier_id"
    verifier_plist="$app/Contents/Library/LaunchDaemons/$verifier_id.plist"
    verifier_team="$(codesign -dvv "$verifier" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$verifier_team" =~ ^[A-Z0-9]{10}$ ]]
    # launchd checks this signed configuration before starting the helper with elevated privileges.
    plutil -insert SpawnConstraint -dictionary "$verifier_plist"
    plutil -insert SpawnConstraint.team-identifier -string "$verifier_team" "$verifier_plist"
    plutil -insert SpawnConstraint.signing-identifier -string "$verifier_id" "$verifier_plist"
    entitlements="$stage/AppShareDevelopment.entitlements"
    cat > "$entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>
EOF
    sign_options=(--options runtime --entitlements "$entitlements")
fi
codesign --force --sign "$sign_identity" --identifier "$bundle_id" --timestamp=none ${sign_options[@]+"${sign_options[@]}"} "$app"
codesign --verify --strict "$app"
if [[ "$sign_identity" != - ]]; then
    signing_requirement="anchor apple generic and identifier \"$bundle_id\" and certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf = H\"$sign_identity\""
    codesign --verify --strict "-R=$signing_requirement" "$app"
    helper_requirement="anchor apple generic and identifier \"dev.appshare.mac.signin-verifier\" and certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf = H\"$sign_identity\""
    codesign --verify --strict "-R=$helper_requirement" "$app/Contents/Library/HelperTools/dev.appshare.mac.signin-verifier"
    rm "$entitlements"
fi
rm -rf "$iconset" "$icon"
trap - EXIT
printf '%s\n' "$app"
