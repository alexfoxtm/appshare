# EmbeddedStatusProof

Offline probe for the iOS embedded-network status decoding of the AppShare
upstream (Sill), pinned at `t3/engine-status` @
`ed98bac65958463139649b0afdb1658440ebec8d` ("fix(network): keep identity and
report the measured path in status").

Files read read-only from an upstream checkout:

- `vendor/sill/Sources/SillMenuBar/EmbeddedStatus.swift` - compiled for real.
- `vendor/sill/iOSClient/EmbeddedNetwork.swift` - source-audited.
- `vendor/sill/Sources/SillMenuBar/TailscaleHost.swift` - source-audited.

`EmbeddedStatus.swift` imports Foundation only, so the probe compiles it with
`main.swift` and decodes a full reply, an empty/old reply, partial replies and
malformed types. `EmbeddedNetwork.swift` (UIKit, AppShareNetwork,
StreamProtocol) and `TailscaleHost.swift` (AppKit, Network, Observation,
SillHostCore) cannot build on macOS with Foundation only, so their identity
merge and the `dropBackend` guard are audited by exact source text, the same
way the Mirror probes audit view functions they cannot instantiate.

Run from the repo root:

    apps/mobile/modules/appshare-network/ios/EmbeddedStatusProof/run.sh \
      --root /path/to/appshare-checkout

`APPSHARE_UPSTREAM_ROOT` is the alternative to `--root`. With neither, the
runner looks for a sibling `appshare-engine-status` checkout next to this
fork's workspace and prints `SKIP` when it is missing - never a false PASS.

Known gap: the engine sends `peerStatus.lastHandshake` and
`network/CONTRACT.md` documents it, but `EmbeddedStatus.swift` does not
declare it, so iOS ignores it as an additive key. The probe pins the decoded
fields with `Mirror` and prints a NOTE for this.
