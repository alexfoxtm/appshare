# AppShareNetwork (Apple)

The Apple half of the AppShare embedded network bridge. It owns the device
key, the paired-Mac pins and QR redemption natively, and exposes the only
seam the mirror module dials through. Android lives in its own lane and is
not touched here.

## Ownership

- Owns: `apps/mobile/modules/appshare-network/ios/**` and this module's
  `expo-module.config.json`.
- Does not touch: `apps/mobile/modules/appshare-network/android/**` (Android
  writer), `appshare-mirror`, `appshare-link`, or any JS route.

## Upstream attribution

Sill (the AppShare host and native clients) is licensed under the Apache
License, Version 2.0; the original copyright notices remain with their
authors. Ported from the pinned sources at
`612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02`:

- `vendor/sill/Sources/AppShareNetwork/AppShareNetwork.swift` (C ABI wrapper)
  -> `ios/NetworkEngine.swift` (engine `call`, `Bridge`)
- `vendor/sill/iOSClient/EmbeddedNetwork.swift` (process singleton, serial
  queue, idempotent close, dial bridge) -> `ios/NetworkEngine.swift`
- `vendor/sill/iOSClient/DeviceIdentity.swift` (tag
  `dev.appshare.ipad.device-key`, `WhenUnlockedThisDeviceOnly`, access group)
  -> `ios/DeviceIdentity.swift`
- `vendor/sill/iOSClient/SavedMacs.swift` (pin rules; legacy list is *not*
  read here) -> `ios/PairedMacs.swift` (minimal store)
- `vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift` ->
  `ios/EmbeddedPairLink.swift`
- `vendor/sill/Sources/StreamProtocol/Pairing.swift` (`PairingProof`, QR path)
  -> `ios/PairingProof.swift`
- `vendor/sill/iOSClient/StreamClient+Remote.swift` (`pairEmbedded(peer:link:)`)
  + `vendor/sill/iOSClient/RemoteConnector.swift` (pairing dial, one address,
  pinned to the link key) + `EmbeddedBridgeFramer.swift` (proof preamble) +
  `Sources/StreamProtocol/RemoteTLS.swift` (client half) ->
  `ios/NetworkPairing.swift` + `ios/SessionDialer.swift`
- `vendor/sill/iOSClient/EmbeddedBridgeFramer.swift` -> proof preamble in
  `ios/SessionDialer.swift`

The fork's bundle IDs are the native apps' own (`dev.appshare.ipad`), so after
an upgrade the same Keychain tag resolves to the device key a Mac already
trusts. No saved-Mac migration is performed in 0.7.0.

## Native interface

- `call(request: String) -> String`: JSON engine ABI. Allowlist:
  `start`, `status`, `login`, `stop`, `logout` are forwarded to
  `appshare_net_call`. `dial`, `close`, `serve`, `claimIngress`, `unserve`
  return `{"ok":false,"error":"not-allowed"}` without touching the engine.
  Unknown or missing ops return `invalid-request`.
- `pair(pairingUrl: String) -> String`: parses `appshare://network-pair`
  natively and redeems it in process. Persists only after the Mac's kind-20
  proof verifies on the pinned session; every unverified outcome rejects with
  a safe code (`peer-offline`, `not-paired`, `identity-mismatch`,
  `proof-rejected`, `wrong-mac`) and writes nothing. Returns only
  `{ok, peer, appId, macKey, environmentId}`.
- `getMacs() -> String`: JSON array of `{peer, macId, name}`. Labels and
  stable IDs only: no pin, key, token or secret.
- `SessionDialer.dial(peer:in:queue:)`: the only API the mirror module uses.
  Pinned TLS `appshare/1` to the saved fingerprint with this device's
  identity, one bridge per dial, generation-guarded callbacks, exact-once
  release. Not exposed to JavaScript.

The current TypeScript seam reads `NativeModules.AppShareNetwork.call` and
`engine.pairing.pair`; the flat `pair` here is adapted by the later TS
binding round (A3). Until then pairing stays unavailable in JS rather than
inventing a success.

Typed-code (PAKE) redemption is not offered: the UI must not offer it until
a later round lands it (see "Unresolved").

## Secrets

- The device key (`dev.appshare.ipad.device-key`), the one-use dial/close
  tokens and the raw QR secret never cross JavaScript and never enter a
  generic dial. Redemption runs in process; each attempt holds one bridge,
  released in `defer`, with the secret zeroed before return.
- Pairing replies and `getMacs` carry the public pin/IDs/labels only. The
  module never logs a raw request, reply or login URL.

## Artifact wiring (reproducible, hash-verified)

The Go engine binary is provisioned out of band and never committed
(`ios/.gitignore` covers `ios/CAppShareNetwork.xcframework/`):

1. Build from the pinned tree (see `network-libs/receipt.md`):
   `network/build.sh apple` at `612a9efd`.
2. Copy `apple/CAppShareNetwork.xcframework` to
   `apps/mobile/modules/appshare-network/ios/CAppShareNetwork.xcframework`
   and verify against the hashes below before `pod install`.
3. `NetworkNotices.txt` stays with the P0 record; keep its text with any
   distribution that embeds the binary.

Expected SHA-256 (from `network-libs/receipt.md`):

- Aggregate framework manifest:
  `578a312dd06ee068ad9c8d65ab84706bfd99657564daf3c86328647ff019`
- `ios-arm64/libCAppShareNetwork.a`:
  `64246e9e39e9b15d5046ad60ff5e7f84877bb8fd867e61af5db962eb2c1aeb71`
- `ios-arm64_x86_64-simulator/libCAppShareNetwork.a`:
  `3dfa7b16b5ef3dba56c1b501412959551cb5b307f10f7af2f8bd6909cdf`
- `macos-arm64_x86_64/libCAppShareNetwork.a`:
  `e8f950c47714cb7026898cc877a5a6898cd351b192cfe52fe32df9cd026e`
- `Info.plist`: `b55431bd623f8ffe34600d0addd05dce72c12beb67a5a3fb419ccfaab26f1`
- Headers `appshare_network.h`: `2c63ce37f863df4adc61e6473a6975d4b334ffd521c73977ac898310042519d2`
- `module.modulemap`: `bdc3695619edfe90c86328f31609c1093a8c301575f4d1b5860d61047718a0a6`
- `NetworkNotices.txt`: `cedad0855c10751656ce5bc24ffb7512da9a4213ebfa85a3e88c2b8aa`

The Swift sources compile without the binary via `canImport(CAppShareNetwork)`
and report `bridge-unavailable` until it is present.

## Proof

Bounded and offline: no real peers, no Keychain, no host contact, no device,
no signing. The pure files (`AppShareNetworkPolicy`, `EmbeddedPairLink`,
`PairingProof`, `PairedMacs`, `NetworkPairing` core) are compiled with
`swiftc -typecheck` and executed as a harness that calls the production code:
allowlist verdicts, link parse/round-trip, HMAC proof verify, positive
verified save, plus rejection (pin mismatch, proof rejection, peer mismatch)
and reset. Expo/Security/Network files are syntax-checked with
`swiftc -parse`. See `~/orca/tmp/appshare-mobile-070/network-apple/receipt.md`.
