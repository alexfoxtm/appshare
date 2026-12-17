#!/bin/bash
# Stages the fixture's sources and compiles it, for run.sh and mutants.py:
#   build.sh ROOT EXE WORK [OVERRIDE]
# ROOT is vendor/sill. OVERRIDE, when given, is a product source whose basename is staged below: it
# is used instead of ROOT's (mutants.py's copy, never the repository's).
set -euo pipefail
root="$1" exe="$2" work="$3" override="${4:-}"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$work"
stage() {
    local src="$1" base
    shift
    base="$(basename "$src")"
    if [ -n "$override" ] && [ "$(basename "$override")" = "$base" ]; then src="$override"; fi
    sed "$@" "$src" > "$work/$base"
}
for src in "$root"/Sources/SillHost/{HostFileReceiver,HostFileStore,HostViewerModeSession,LockPolicy,PrivacyPolicy,HostIdentity,OriginPolicy}.swift "$root/iOSClient/SharedInbox.swift"; do
    stage "$src" '/^import StreamProtocol$/d'
done
# UIKit's announcement sink is a fixture here; the production Apple sender and pairing record are compiled unchanged.
stage "$root/iOSClient/AppleFileSender.swift" -e '/^import UIKit$/d' -e '/^import StreamProtocol$/d'
python3 "$here/production-seams.py" "$root/iOSClient" "$work/AppleSeams.swift"
swiftc -package-name AppShareUploadFixture "$root"/Sources/StreamProtocol/*.swift "$work"/*.swift "$root/iOSClient/MacTerminalSessionStore.swift" "$here/AppleFixture.swift" "$here/main.swift" -o "$exe"
