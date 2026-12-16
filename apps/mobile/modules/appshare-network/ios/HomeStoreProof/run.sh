#!/bin/bash
# Build and run the Home pairing store proof against the exact module sources.
# Offline: no Keychain, no device, no host contact.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
ios="$(cd "$here/.." && pwd)"
out="$(mktemp -d "${TMPDIR:-/tmp}/home-store-proof.XXXXXX")"
trap 'rm -rf "$out"' EXIT
swiftc -o "$out/proof" \
  "$ios/RemoteIdentity.swift" "$ios/PairedMacs.swift" "$ios/DeviceIdentity.swift" \
  "$ios/AppShareNetworkPolicy.swift" "$ios/EmbeddedPairLink.swift" "$ios/PairingWire.swift" \
  "$ios/PairingProof.swift" "$ios/HomePathStatus.swift" "$ios/NetworkEngine.swift" \
  "$ios/SessionDialer.swift" "$ios/NetworkPairing.swift" "$ios/LANDiscoverySeam.swift" \
  "$ios/LANBrowseSeam.swift" "$ios/LANBrowseAdapter.swift" "$ios/LANKeepalive.swift" \
  "$ios/LANAuthenticatedSession.swift" "$ios/LANPairLink.swift" "$ios/HomeMirrorRoute.swift" \
  "$ios/LANPairing.swift" "$ios/HomePairingStore.swift" "$here/main.swift"
"$out/proof"
