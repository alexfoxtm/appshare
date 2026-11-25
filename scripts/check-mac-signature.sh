#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/mac-signing.sh"
[[ $# == 1 ]] || mac_signing_fail "usage: $0 APP"
app="$1"
helper="$app/Contents/Library/HelperTools/$mac_verifier_id"
mac_check_fingerprint_format

check_code() {
    local path="$1" identifier="$2" info authority requirement actual
    info="$(/usr/bin/codesign --display --verbose=4 "$path" 2>&1)" ||
        mac_signing_fail "$identifier has no readable code signature."
    if grep -Eq '^Signature=adhoc$|^CodeDirectory .*flags=0x[[:xdigit:]]+\([^)]*adhoc' <<<"$info"; then
        mac_signing_fail "$identifier is ad hoc signed."
    fi
    grep -Fxq "TeamIdentifier=$mac_team" <<<"$info" ||
        mac_signing_fail "$identifier has a missing or incorrect team (expected $mac_team)."
    authority="$(awk '/^Authority=/ && !found++ { print substr($0, 11) }' <<<"$info")"
    [[ "$authority" == "Apple Development: "?*" ($mac_cert_id)" ]] ||
        mac_signing_fail "$identifier has the wrong leaf Authority (expected Apple Development ($mac_cert_id))."
    grep -Fxq "Identifier=$identifier" <<<"$info" ||
        mac_signing_fail "$identifier has the wrong signing identifier."
    grep -Eq '^CodeDirectory .*flags=0x[[:xdigit:]]+\(([^)]*,)?runtime(,|\))' <<<"$info" ||
        mac_signing_fail "$identifier lacks hardened runtime."

    if [[ "$identifier" == "$mac_bundle_id" ]]; then
        actual="$(/usr/bin/codesign --display --requirements - "$path" 2>/dev/null)" ||
            mac_signing_fail "$identifier has no readable designated requirement."
        requirement="designated => identifier \"$identifier\" and anchor apple generic and certificate leaf[subject.CN] = \"$authority\" and certificate 1[field.$mac_development_oid] /* exists */"
        [[ "$actual" == "$requirement" ]] ||
            mac_signing_fail "$identifier does not use the default Apple Development designated requirement."
    fi

    # Verification only. The designated requirement retains Apple's certificate-name form.
    requirement="anchor apple generic and identifier \"$identifier\" and certificate 1[field.$mac_development_oid] exists and certificate leaf = H\"$mac_fingerprint\""
    /usr/bin/codesign --verify --strict "-R=$requirement" "$path" ||
        mac_signing_fail "$identifier failed strict verification for the selected Apple Development certificate."
}

check_code "$app" "$mac_bundle_id"
check_code "$helper" "$mac_verifier_id"
entitlements="$(/usr/bin/codesign --display --entitlements - --xml "$app" 2>/dev/null)" ||
    mac_signing_fail 'Could not read AppShare entitlements.'
[[ "$(plutil -extract com\\.apple\\.security\\.automation\\.apple-events raw -expect bool -o - - <<<"$entitlements" 2>/dev/null)" == true ]] ||
    mac_signing_fail 'AppShare is missing the enabled apple-events entitlement.'
verifier_plist="$app/Contents/Library/LaunchDaemons/$mac_verifier_id.plist"
[[ "$(plutil -extract SpawnConstraint.team-identifier raw "$verifier_plist")" == "$mac_team" &&
   "$(plutil -extract SpawnConstraint.signing-identifier raw "$verifier_plist")" == "$mac_verifier_id" ]] ||
    mac_signing_fail 'The sign-in verifier SpawnConstraint is missing or incorrect.'
/usr/bin/codesign --verify --strict --deep "$app" ||
    mac_signing_fail 'AppShare failed strict verification of nested code.'
