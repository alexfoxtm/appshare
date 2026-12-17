#!/bin/bash
# MicrophoneGrant: one microphone grant per pairing identity in the protected trust list, the first
# arm asking once and later arms not, revoke keeping the pairing, and old trust lists unchanged.
#   Tests/checks/mic-trust/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
