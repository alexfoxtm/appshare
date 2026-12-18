#!/bin/bash
# PairingOverlay.linkActions (iOSClient/PairingOverlay.swift, issue 194): while a pairing is
# working, Enter Code Instead / Scan Code Instead cannot be activated; Cancel still stops it.
#   Tests/checks/pairing-overlay-toggle/run.sh   run the source check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/pairing-overlay-toggle.py" "$root"
