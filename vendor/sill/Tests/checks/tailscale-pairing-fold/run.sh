#!/bin/bash
# Pair over Tailscale on the iPhone Duo (issue 196): the form is an inline connect-screen card,
# placed with ConnectLayout's leading page (book) and room above the fold (laptop), not a system
# sheet, and keeps cancel/escape and successful-close wiring.
#   Tests/checks/tailscale-pairing-fold/run.sh   compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/DuoPosture.swift Sources/StreamProtocol/DesignTokens.swift "$here/main.swift" -o "$out/check"
"$out/check"
