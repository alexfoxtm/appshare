#!/bin/bash
# Embeds AppShare's on-demand sign-in verifier daemon (vendor/sill/Sources/SignInVerifierCore) into an unsigned
# AppShare.app and signs the helper. The caller signs the app afterwards with the same identity.
#   scripts/embed-signin-verifier.sh APP HELPER_BINARY SIGN_IDENTITY
# SIGN_IDENTITY is "-" (ad hoc: the helper then refuses to start, by design) or the 40-digit fingerprint of an Apple
# Development identity. Never registers, installs or approves anything: SMAppService does that from the app, after
# the user's approval in System Settings.
set -euo pipefail
app="$1" helper_bin="$2" identity="$3"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
label=dev.appshare.mac.signin-verifier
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
codesign --force --sign "$identity" --identifier "$label" --options runtime --timestamp=none "$helper"
