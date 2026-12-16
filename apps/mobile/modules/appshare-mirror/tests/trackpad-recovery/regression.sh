#!/bin/bash
# Compile the real MirrorSession with TrackpadRecovery.swift appended to a
# disposable copy, then run it. Usage: bash regression.sh [repo-root]
# tests/run-probes.sh runs it as the TrackpadRecovery probe.
# The source defaults to the repository this script is checked into.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here" && git rev-parse --show-toplevel 2>/dev/null || true)"
source="${1:-${repo:-}}"
if [[ -z "$source" ]]; then
  echo "usage: $0 <repo-root>" >&2
  exit 2
fi
out="$(mktemp -d "${TMPDIR:-/tmp}/trackpad-recovery.XXXXXX")"
trap 'rm -rf "$out"' EXIT
cd "$source/apps/mobile/modules/appshare-mirror/ios"
cat MirrorSession.swift "$here/TrackpadRecovery.swift" > "$out/SessionProbe.swift"
swiftc -parse-as-library "$out/SessionProbe.swift" \
  Mirror{Transport,ControlConsent,PicturePolicy,Geometry,RemoteLiveness,LiveTransport,Audio,InputMode,FocusPolicy,FocusKeyboard,ReconnectPolicy,ModuleLifecycle,HostSettings,SlowLink,Spaces}.swift \
  HomeTerminalWire.swift \
  -o "$out/probe"
"$out/probe"
