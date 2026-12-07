#!/bin/bash
# Copies the approval daemon into an unsigned AppShare.app and signs that helper.
# Not called by scripts/build-mac-app.sh. Do not run it until ApprovalDaemon is the binary you mean to embed.
#   scripts/embed-approval-daemon.sh APP HELPER_BINARY
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 APP HELPER_BINARY" >&2; exit 2; }
app="$1" helper_bin="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/scripts/mac-signing.sh"
mac_check_fingerprint_format
label="dev.appshare.mac.approval"
helper="$app/Contents/Library/HelperTools/$label"
plist="$app/Contents/Library/LaunchDaemons/$label.plist"

mkdir -p "$(dirname "$helper")" "$(dirname "$plist")"
install -m 755 "$helper_bin" "$helper"
install -m 644 "$root/vendor/sill/Packaging/$label.plist" "$plist"
plutil -lint -s "$plist"
[[ "$(plutil -extract BundleProgram raw "$plist")" == "Contents/Library/HelperTools/$label" ]]
[[ "$(plutil -extract SpawnConstraint.signing-identifier raw "$plist")" == "$label" ]]

if otool -L "$helper" | tail -n +2 | awk '{print $1}' | grep -vqE '^/(usr/lib|System/Library)/'; then
    echo "The approval daemon links a library outside the system." >&2
    exit 1
fi
/usr/bin/codesign --force --sign "$mac_fingerprint" --identifier "$label" --options runtime --timestamp=none "$helper"
