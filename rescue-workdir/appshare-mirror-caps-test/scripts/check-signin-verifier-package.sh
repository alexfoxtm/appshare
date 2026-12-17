#!/bin/bash
# Checks AppShare's sign-in verifier packaging, read-only: no SMAppService registration, no install, no System
# Settings, no sudo, no launchctl changes.
#   scripts/check-signin-verifier-package.sh            build a staging AppShare.app (stub executable) in ~/orca/tmp,
#                                                       embed and sign the helper, check it, delete the stage
#   scripts/check-signin-verifier-package.sh APP        check an already built AppShare.app as it is
# The disposable stub and packaged app use the same Apple Development signing policy.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/scripts/mac-signing.sh"
label="$mac_verifier_id"
fail() { echo "signin-verifier package: $*" >&2; exit 1; }

[[ $# -le 1 ]] || fail "usage: $0 [APP]"
if [[ $# == 1 ]]; then
    app="$1"
else
    mac_resolve_identity
    mkdir -p "$HOME/orca/tmp"
    stage="$(mktemp -d "$HOME/orca/tmp/appshare-verifier.XXXXXX")"
    trap 'rm -rf "$stage"' EXIT
    swift build --package-path "$root/vendor/sill" --scratch-path "$stage/swiftpm" -c release --product SignInVerifierHelper >&2
    bin="$(swift build --package-path "$root/vendor/sill" --scratch-path "$stage/swiftpm" -c release --show-bin-path)"
    app="$stage/AppShare.app"
    mkdir -p "$app/Contents/MacOS"
    printf 'int main(void) { return 0; }\n' > "$stage/stub.c"
    xcrun clang -O2 -mmacosx-version-min=14.0 "$stage/stub.c" -o "$app/Contents/MacOS/AppShare"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$mac_bundle_id</string>
<key>CFBundleExecutable</key><string>AppShare</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
    "$root/scripts/embed-signin-verifier.sh" "$app" "$bin/SignInVerifierHelper"
    mac_sign_app "$app" "$stage/AppShareDevelopment.entitlements"
fi

helper="$app/Contents/Library/HelperTools/$label"
plist="$app/Contents/Library/LaunchDaemons/$label.plist"
[[ -x "$helper" && -f "$plist" ]] || fail "the helper or its launchd plist is missing"

# The launchd plist: exactly these keys, on demand, no environment, no program arguments.
keys="$(plutil -convert json -o - "$plist" | python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))')"
[[ "$keys" == "AssociatedBundleIdentifiers BundleProgram Label MachServices ProcessType SpawnConstraint" ]] ||
    fail "plist keys: $keys"
[[ "$(plutil -extract Label raw "$plist")" == "$label" ]] || fail "label"
[[ "$(plutil -extract BundleProgram raw "$plist")" == "Contents/Library/HelperTools/$label" ]] || fail "BundleProgram"
[[ "$(plutil -extract AssociatedBundleIdentifiers.0 raw "$plist")" == "$mac_bundle_id" ]] || fail "associated bundle"
[[ "$(plutil -extract MachServices json -o - "$plist")" == "{\"$label\":true}" ]] || fail "Mach service"

"$root/scripts/check-mac-signature.sh" "$app"
[[ -z "$(codesign -d --entitlements - --xml "$helper" 2>/dev/null)" ]] || fail "the helper carries entitlements"
if otool -L "$helper" | tail -n +2 | awk '{print $1}' | grep -vqE '^/(usr/lib|System/Library)/'; then fail "non-system library"; fi
if strings "$helper" | grep -Eq '/usr/sbin/netstat|/bin/sh|DYLD_'; then fail "the helper names a shell, netstat or DYLD"; fi

echo "signin-verifier package: ok ($app; nothing registered or installed)"
