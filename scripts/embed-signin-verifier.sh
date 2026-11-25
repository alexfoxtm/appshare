#!/bin/bash
# Embeds AppShare's on-demand sign-in verifier daemon (vendor/sill/Sources/SignInVerifierCore) into an unsigned
# AppShare.app and signs the helper. The caller signs the app afterwards with the same identity.
#   scripts/embed-signin-verifier.sh APP HELPER_BINARY
# Never registers, installs or approves anything. SMAppService does that from the app
# after approval in System Settings.
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 APP HELPER_BINARY" >&2; exit 2; }
app="$1" helper_bin="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/scripts/mac-signing.sh"
mac_check_fingerprint_format
label="$mac_verifier_id"
helper="$app/Contents/Library/HelperTools/$label"
plist="$app/Contents/Library/LaunchDaemons/$label.plist"

mkdir -p "$(dirname "$helper")" "$(dirname "$plist")"
install -m 755 "$helper_bin" "$helper"
install -m 644 "$root/vendor/sill/Packaging/$label.plist" "$plist"
plutil -lint -s "$plist"
[[ "$(plutil -extract BundleProgram raw "$plist")" == "Contents/Library/HelperTools/$label" ]]

# Only the system's own libraries: nothing loaded from a path the user could write.
if otool -L "$helper" | tail -n +2 | awk '{print $1}' | grep -vqE '^/(usr/lib|System/Library)/'; then
    echo "The sign-in verifier links a library outside the system." >&2
    exit 1
fi
# Hardened runtime, no entitlements: library validation on, no DYLD_* honoured.
/usr/bin/codesign --force --sign "$mac_fingerprint" --identifier "$label" --options runtime --timestamp=none "$helper"
