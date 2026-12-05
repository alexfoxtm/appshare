#!/bin/bash
# Two disposable paths: a verified share/save and cancellation, isolation and rejection.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sill="$(cd "$here/../../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/appshare-upload.XXXXXX")"
trap 'rm -rf "$work"' EXIT
for src in "$sill"/Sources/SillHost/{HostFileReceiver,HostFileStore,LockPolicy,HostIdentity,OriginPolicy}.swift "$sill/iOSClient/SharedInbox.swift"; do
    sed '/^import StreamProtocol$/d' "$src" > "$work/$(basename "$src")"
done
# UIKit's announcement sink is a fixture here; the production Apple sender and pairing record are compiled unchanged.
sed -e '/^import UIKit$/d' -e '/^import StreamProtocol$/d' "$sill/iOSClient/AppleFileSender.swift" > "$work/AppleFileSender.swift"
python3 "$here/production-seams.py" "$sill/iOSClient" "$work/AppleSeams.swift"
swiftc -package-name AppShareUploadFixture "$sill"/Sources/StreamProtocol/*.swift "$work"/*.swift "$sill/iOSClient/MacTerminalSessionStore.swift" "$here/AppleFixture.swift" "$here/main.swift" -o "$work/check"
mkdir -p "$work/foundation-temp"
printf 'keep' > "$work/sibling-sentinel"
TMPDIR="$work/foundation-temp" "$work/check" "$work"
python3 "$here/profiles.py" "$sill/../.."
