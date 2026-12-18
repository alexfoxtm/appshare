#!/bin/bash
# Two disposable paths: a verified share/save and cancellation, isolation and rejection.
#   Tests/checks/file-upload/run.sh             compile and run the check
#   Tests/checks/file-upload/run.sh --mutants   one-line mutants of the checked files; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
sill="$root"
work="$(mktemp -d "${TMPDIR:-/tmp}/appshare-upload.XXXXXX")"
trap 'rm -rf "$work"' EXIT
for src in "$sill"/Sources/SillHost/{HostFileReceiver,HostFileStore,HostViewerModeSession,LockPolicy,PrivacyPolicy,HostIdentity,OriginPolicy}.swift "$sill/iOSClient/SharedInbox.swift"; do
    sed '/^import StreamProtocol$/d' "$src" > "$work/$(basename "$src")"
done
# UIKit's announcement sink is a fixture here; the production Apple sender and pairing record are compiled unchanged.
sed -e '/^import UIKit$/d' -e '/^import StreamProtocol$/d' "$sill/iOSClient/AppleFileSender.swift" > "$work/AppleFileSender.swift"
python3 "$here/production-seams.py" "$sill/iOSClient" "$work/AppleSeams.swift"
swiftc -package-name AppShareUploadFixture "$sill"/Sources/StreamProtocol/*.swift "$work"/*.swift "$sill/iOSClient/MacTerminalSessionStore.swift" "$here/AppleFixture.swift" "$here/main.swift" -o "$work/check"
"$work/check" "$work"
python3 "$here/profiles.py" "$sill/../.."
