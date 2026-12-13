#!/bin/bash
# Build a simulator bundle, or a device binary for later signing.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-simulator}" in
    simulator) platform="iOS Simulator"; sdk=iphonesimulator ;;
    device) platform=iOS; sdk=iphoneos ;;
    *) echo "Usage: $0 [simulator|device]" >&2; exit 2 ;;
esac
build="$(python3 "$root/scripts/next-build-number.py" ipad)"
"$root/network/build.sh" apple >&2
build_root="$HOME/orca/tmp/appshare-ipad-build"
mkdir -p "$build_root"
out="$(mktemp -d "$build_root/$sdk-$build.XXXXXX")"
xcodebuild -project "$root/vendor/sill/iOSClient/Sill.xcodeproj" -scheme Sill -configuration Release \
    -destination "generic/platform=$platform" -derivedDataPath "$out" \
    MARKETING_VERSION="$(cat "$root/VERSION")" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO build >&2
app="$out/Build/Products/Release-$sdk/AppShare.app"
test -d "$app"
python3 "$root/scripts/check-product-artifacts.py" --ipad "$app" --ipad-build "$build" >&2
printf '%s\n' "$app"
