#!/bin/bash
# Build a simulator bundle, or a device binary for later signing.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-simulator}" in
    simulator) platform="iOS Simulator"; sdk=iphonesimulator ;;
    device) platform=iOS; sdk=iphoneos ;;
    *) echo "Usage: $0 [simulator|device]" >&2; exit 2 ;;
esac
"$root/network/build.sh" apple >&2
out="$HOME/orca/tmp/appshare-ipad-build/$sdk"
mkdir -p "$out"
xcodebuild -project "$root/vendor/sill/iOSClient/Sill.xcodeproj" -scheme Sill -configuration Release \
    -destination "generic/platform=$platform" -derivedDataPath "$out" \
    MARKETING_VERSION="$(cat "$root/VERSION")" CODE_SIGNING_ALLOWED=NO build >&2
app="$out/Build/Products/Release-$sdk/AppShare.app"
test -d "$app"
printf '%s\n' "$app"
