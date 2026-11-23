#!/bin/bash
# Checks AppShare's sign-in verifier packaging, read-only: no SMAppService registration, no install, no System
# Settings, no sudo, no launchctl changes.
#   scripts/check-signin-verifier-package.sh            build a staging AppShare.app (stub executable) in ~/orca/tmp,
#                                                       embed and sign the helper, check it, delete the stage
#   scripts/check-signin-verifier-package.sh APP        check an already built AppShare.app as it is
# Signs with APPSHARE_MAC_SIGN_IDENTITY (the 40-digit fingerprint of an Apple Development identity) when set, else ad hoc.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
label=dev.appshare.mac.signin-verifier
identity="${APPSHARE_MAC_SIGN_IDENTITY:--}"
fail() { echo "signin-verifier package: $*" >&2; exit 1; }

if [[ $# -ge 1 ]]; then
    app="$1"
else
    mkdir -p "$HOME/orca/tmp"
    stage="$(mktemp -d "$HOME/orca/tmp/appshare-verifier.XXXXXX")"
    trap 'rm -rf "$stage"' EXIT
    swift build --package-path "$root/vendor/sill" --scratch-path "$stage/swiftpm" -c release --product SignInVerifierHelper >&2
    bin="$(swift build --package-path "$root/vendor/sill" --scratch-path "$stage/swiftpm" -c release --show-bin-path)"
    app="$stage/AppShare.app"
    mkdir -p "$app/Contents/MacOS"
    printf 'int main(void) { return 0; }\n' > "$stage/stub.c"
    xcrun clang -O2 -mmacosx-version-min=14.0 "$stage/stub.c" -o "$app/Contents/MacOS/AppShare"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.appshare.mac</string>
<key>CFBundleExecutable</key><string>AppShare</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
    "$root/scripts/embed-signin-verifier.sh" "$app" "$bin/SignInVerifierHelper" "$identity"
    codesign --force --sign "$identity" --identifier dev.appshare.mac --options runtime --timestamp=none "$app"
fi

helper="$app/Contents/Library/HelperTools/$label"
plist="$app/Contents/Library/LaunchDaemons/$label.plist"
[[ -x "$helper" && -f "$plist" ]] || fail "the helper or its launchd plist is missing"

# The launchd plist: exactly these keys, on demand, no environment, no program arguments.
keys="$(plutil -convert json -o - "$plist" | python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))')"
# SpawnConstraint: the launch constraint root's packaging adds to the staged plist (team and signing identifier).
[[ "$keys" == "AssociatedBundleIdentifiers BundleProgram Label MachServices ProcessType" \
   || "$keys" == "AssociatedBundleIdentifiers BundleProgram Label MachServices ProcessType SpawnConstraint" ]] || fail "plist keys: $keys"
[[ "$(plutil -extract Label raw "$plist")" == "$label" ]] || fail "label"
[[ "$(plutil -extract BundleProgram raw "$plist")" == "Contents/Library/HelperTools/$label" ]] || fail "BundleProgram"
[[ "$(plutil -extract AssociatedBundleIdentifiers.0 raw "$plist")" == dev.appshare.mac ]] || fail "associated bundle"
[[ "$(plutil -extract MachServices json -o - "$plist")" == "{\"$label\":true}" ]] || fail "Mach service"

# Signatures: the bundle seals the helper; the helper is its own code with its own identifier, hardened, no entitlements.
codesign --verify --strict --deep "$app" || fail "the app's signature"
codesign --verify --strict "$helper" || fail "the helper's signature"
info="$(codesign -dvv "$helper" 2>&1)"
grep -q "^Identifier=$label$" <<<"$info" || fail "helper identifier"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<<"$info" || fail "helper without the hardened runtime"
[[ -z "$(codesign -d --entitlements - --xml "$helper" 2>/dev/null)" ]] || fail "the helper carries entitlements"
if otool -L "$helper" | tail -n +2 | awk '{print $1}' | grep -vqE '^/(usr/lib|System/Library)/'; then fail "non-system library"; fi
if strings "$helper" | grep -Eq '/usr/sbin/netstat|/bin/sh|DYLD_'; then fail "the helper names a shell, netstat or DYLD"; fi

team_of() { codesign -dvv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
if [[ "$(team_of "$helper")" == "not set" || -z "$(team_of "$helper")" ]]; then
    echo "signin-verifier package: ad-hoc signed (the helper refuses to start without a team, by design)"
else
    [[ "$(team_of "$helper")" == "$(team_of "$app")" ]] || fail "helper and app teams differ"
    for pair in "dev.appshare.mac:$app" "$label:$helper"; do
        id="${pair%%:*}" path="${pair#*:}"
        req="anchor apple generic and identifier \"$id\" and certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf[subject.OU] = \"$(team_of "$helper")\""
        codesign --verify --strict "-R=$req" "$path" || fail "$id does not satisfy the verifier's requirement"
    done
    echo "signin-verifier package: Apple Development signed, team $(team_of "$helper")"
fi
echo "signin-verifier package: ok ($app; nothing registered or installed)"
