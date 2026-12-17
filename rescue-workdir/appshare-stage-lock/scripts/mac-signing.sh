# Shared policy for AppShare's Mac build, signature check and deploy.
mac_bundle_id=dev.appshare.mac
mac_verifier_id="$mac_bundle_id.signin-verifier"
mac_team=5H4D7574Z4
mac_cert_id=86RNYWFF97
mac_default_fingerprint=80F731EE19E02914C4634D57E8F7B1ADDDD63FD2
mac_development_oid=1.2.840.113635.100.6.2.1
mac_fingerprint="${APPSHARE_MAC_SIGN_IDENTITY-$mac_default_fingerprint}"

mac_signing_fail() { printf 'AppShare Mac signing: %s\n' "$*" >&2; exit 1; }

mac_check_fingerprint_format() {
    [[ "$mac_fingerprint" =~ ^[0-9A-Fa-f]{40}$ ]] ||
        mac_signing_fail 'APPSHARE_MAC_SIGN_IDENTITY must be a 40-digit hexadecimal certificate fingerprint.'
}

mac_resolve_identity() {
    mac_check_fingerprint_format
    if ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/awk \
        -v fingerprint="$mac_fingerprint" -v suffix="($mac_cert_id)\"" '
        toupper($2) == toupper(fingerprint) &&
        index($0, "\"Apple Development: ") &&
        substr($0, length($0) - length(suffix) + 1) == suffix { found=1 }
        END { exit !found }
    '; then
        mac_signing_fail "Apple Development identity ($mac_cert_id), fingerprint $mac_fingerprint, is unavailable or invalid."
    fi
    # A certificate with the same display-name suffix can belong to another team.
    if ! /usr/bin/security find-certificate -a -c 'Apple Development:' -p | python3 -c '
import hashlib
import re
import ssl
import subprocess
import sys

fingerprint, team = sys.argv[1:]
for cert in re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", sys.stdin.buffer.read(), re.S):
    der = ssl.PEM_cert_to_DER_cert(cert.decode("ascii"))
    if hashlib.sha1(der).hexdigest().upper() != fingerprint.upper():
        continue
    subject = subprocess.check_output(
        ["/usr/bin/openssl", "x509", "-noout", "-subject", "-nameopt", "sep_multiline,sname"],
        input=cert + b"\n",
    )
    if b"OU=" + team.encode("ascii") in (line.strip() for line in subject.splitlines()):
        sys.exit(0)
sys.exit(1)
' "$mac_fingerprint" "$mac_team"; then
        mac_signing_fail "The selected Apple Development certificate does not belong to team $mac_team."
    fi
}

mac_sign_app() {
    local app="$1" entitlements="$2"
    local plist="$app/Contents/Library/LaunchDaemons/$mac_verifier_id.plist"
    # launchd checks the signed configuration before starting the elevated helper.
    plutil -insert SpawnConstraint -dictionary "$plist"
    plutil -insert SpawnConstraint.team-identifier -string "$mac_team" "$plist"
    plutil -insert SpawnConstraint.signing-identifier -string "$mac_verifier_id" "$plist"
    cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>
PLIST
    /usr/bin/codesign --force --sign "$mac_fingerprint" --identifier "$mac_bundle_id" \
        --options runtime --entitlements "$entitlements" --timestamp=none "$app"
}
