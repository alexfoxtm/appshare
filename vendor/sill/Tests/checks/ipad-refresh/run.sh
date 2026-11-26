#!/bin/bash
# The iPad refresh (Sources/IPadRefresh), compiled as one module with main.swift (build.sh): profile
# selection, the renewal's guard and restore, "No Accounts", the entitlements and the code
# requirement, the install's one retry, the scheduler, the stored build's stamp and inventory, and
# the pins against scripts/mac-signing.sh. Every command is faked: nothing provisions, signs,
# installs or moves a real profile. The certificates are throwaway self-signed ones made here.
#   Tests/checks/ipad-refresh/run.sh             compile and run the check
#   Tests/checks/ipad-refresh/run.sh --mutants   one-rule mutants of the sources; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
mode="${1:-}"
rm -f "$out/check"
"$here/build.sh" "$root" "$out/check"
[ -x "$out/check" ] || { echo "$name: did not compile" >&2; exit 1; }

certs="$out/certs"
rm -rf "$certs"; mkdir -p "$certs"
make_cert() {   # make_cert NAME SUBJECT
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -subj "$2" -days 2 \
        -keyout "$certs/$1.key" -out "$certs/$1.pem" >/dev/null 2>&1
    /usr/bin/openssl x509 -in "$certs/$1.pem" -outform DER -out "$certs/$1.der"
}
make_cert cert "/CN=Apple Development: Check (CHECKCERT1)/OU=CHECKTEAM1/O=Check"
make_cert other "/CN=Apple Development: Other (OTHERCERT1)/OU=OTHERTEAM1/O=Other"

signing="$root/../../scripts/mac-signing.sh"
value() { sed -n "s/^$1=\\([A-Za-z0-9]*\\).*/\\1/p" "$signing" | head -n 1; }
MAC_TEAM="$(value mac_team)"; MAC_CERT_ID="$(value mac_cert_id)"; MAC_FINGERPRINT="$(value mac_default_fingerprint)"
export IPAD_CHECK_CERT_DIR="$certs" MAC_TEAM MAC_CERT_ID MAC_FINGERPRINT
if [ "$mode" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
"$out/check"
