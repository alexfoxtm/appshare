#!/bin/bash
# Compile the real MirrorSession from the given source tree with the lane
# fixture appended, then run it. Usage: bash regression.sh [source-dir]
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
export TMPDIR="$here/build"
mkdir -p "$TMPDIR"
out="$(mktemp -d "$TMPDIR/regression.XXXXXX")"
cd "${1:-$here/source}/apps/mobile/modules/appshare-mirror/ios"
cat MirrorSession.swift "$here/TrackpadRecovery.swift" > "$out/SessionProbe.swift"
swiftc -parse-as-library "$out/SessionProbe.swift" \
  Mirror{Transport,ControlConsent,PicturePolicy,Geometry,RemoteLiveness,LiveTransport,Audio,InputMode,FocusPolicy,FocusKeyboard,ReconnectPolicy,ModuleLifecycle}.swift \
  HomeTerminalWire.swift \
  -o "$out/probe"
"$out/probe"
