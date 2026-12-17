#!/bin/bash
# Build a simulator bundle, or a device binary for later signing.
set -euo pipefail
printf 'error: the iPhone and iPad are the T3 app; build them from the T3 phone app (apps/mobile).\n' >&2
exit 2
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-simulator}" in
    simulator) platform="iOS Simulator"; sdk=iphonesimulator ;;
    device) platform=iOS; sdk=iphoneos ;;
    *) echo "Usage: $0 [simulator|device]" >&2; exit 2 ;;
esac
build="$(python3 "$root/scripts/next-build-number.py" ipad)"
"$root/network/build.sh" apple >&2
# shellcheck source=scripts/build-output.sh
source "$root/scripts/build-output.sh"
build_output_begin "$sdk-unsigned"
trap build_output_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
out="$build_scratch/dd"
if ! xcodebuild -project "$root/vendor/sill/iOSClient/Sill.xcodeproj" -scheme Sill -configuration Release \
    -destination "generic/platform=$platform" -derivedDataPath "$out" \
    MARKETING_VERSION="$(cat "$root/VERSION")" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO build >"$build_scratch/xcodebuild.log" 2>&1; then
    tail -n 80 "$build_scratch/xcodebuild.log" >&2
    exit 1
fi
app="$out/Build/Products/Release-$sdk/AppShare.app"
test -d "$app"
verify_unsigned_ipad() {
    python3 "$root/scripts/check-product-artifacts.py" --ipad "$1" --ipad-build "$2" >&2
}
build_output_publish "$app" "$build" verify_unsigned_ipad "$root" \
    "$build_scratch/xcodebuild.log" "$app.dSYM"
printf '%s\n' "$build_published"
