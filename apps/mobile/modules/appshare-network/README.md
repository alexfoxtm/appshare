# AppShareNetwork (Apple)

The Apple half of the AppShare embedded network bridge. It owns the device
key, the paired-Mac pins and QR redemption natively, and exposes the only
seam the mirror module dials through. Android lives in its own lane and is
not touched here.

## Ownership

- Owns: `apps/mobile/modules/appshare-network/ios/**` and this module's
  `expo-module.config.json`.
- Does not touch: `apps/mobile/modules/appshare-network/android/**` (Android
  writer), `appshare-mirror`, `appshare-link`, or any JS/TS route.

## Upstream attribution

Sill (the AppShare host and native clients) is licensed under the Apache
License, Version 2.0; the original copyright notices remain with their
authors. Ported from the pinned sources at
`612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02`:

- `vendor/sill/Sources/AppShareNetwork/AppShareNetwork.swift` (C ABI wrapper)
  -> `ios/NetworkEngine.swift` (canonical engine calls, `Bridge`)
- `vendor/sill/iOSClient/EmbeddedNetwork.swift` (process singleton, serial
  queue, idempotent close, dial bridge, fixed dir/role, login-URL shape)
  -> `ios/NetworkEngine.swift`
- `vendor/sill/iOSClient/DeviceIdentity.swift` + `SavedMacs.swift`
  (`DeviceKeyPolicy`) (tag `dev.appshare.ipad.device-key`,
  `WhenUnlockedThisDeviceOnly`, access group, read/read-back/add lifecycle)
  -> `ios/DeviceIdentity.swift`
- `vendor/sill/Sources/StreamProtocol/RemoteIdentity.swift` (Base64URL, SPKI,
  MacID, self-signed certificate, `RemoteIdentity` TLS identity, DER)
  -> `ios/RemoteIdentity.swift`
- `vendor/sill/iOSClient/SavedMacs.swift` (pin rules; the legacy list itself
  is *not* read here) -> `ios/PairedMacs.swift` (minimal store)
- `vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift` ->
  `ios/EmbeddedPairLink.swift`
- `vendor/sill/Sources/StreamProtocol/Pairing.swift` (`PairingProof` QR path,
  compare code) -> `ios/PairingProof.swift`
- `vendor/sill/Sources/StreamProtocol/Remote.swift` (PairRequest,
  PairCompareAnswer, PairResult) + `StreamMessage.swift` (14-byte header,
  kinds, payload bounds) + `Compatibility.swift` (Hello) + `Switcher.swift`
  (`Wire`: plain JSON) -> `ios/PairingWire.swift`
- `vendor/sill/Sources/StreamProtocol/RemoteTLS.swift` (client half: TLS 1.3,
  tickets/resumption off, pin-only verify, ALPNs, TCP options) +
  `vendor/sill/iOSClient/RemoteDialPolicy.swift` (deadlines) ->
  `ios/PairingWire.swift` + `ios/SessionDialer.swift`
- `vendor/sill/iOSClient/StreamClient+Remote.swift` (`pairEmbedded(peer:link:)`,
  exchange, showComparison/accept/decline/endComparison, afterComparison,
  paired, comparison hold) -> `ios/NetworkPairing.swift`
- `vendor/sill/iOSClient/RemoteConnector.swift` (session `.session` pin,
  pairing `.pairing` pin, one address at a time, ALPN rejection, stagger /
  whole-dial deadlines) + `vendor/sill/iOSClient/EmbeddedBridgeFramer.swift`
  (proof preamble) -> `ios/SessionDialer.swift`
- `vendor/sill/Sources/SillHost/Door.swift` (kind-19 intake: 4 s / 4 KiB
  bound, one kind 20 back, then close) documents the host half.

The fork's production bundle IDs are the native apps' own
(`dev.appshare.ipad`), so after an upgrade the same Keychain entry resolves
to the device key a Mac already trusts. No saved-Mac migration is performed
in 0.7.0.

## Native interface (consumer seam)

Expo surface (all safe; no raw secrets, tokens or URLs cross):

- `call(request: String) -> String`: strict-scanned (`strictOp` rejects
  duplicate keys, `"Op"` case-variants, unexpected keys and unknown ops),
  then a canonically built native request with the fixed app-private dir and
  `role: "ipad"`; replies are projected per operation. `dial`/`close`/`serve`/
  `claimIngress`/`unserve` return `not-allowed` without touching the engine.
- `getMacs() -> String`: JSON array of `{peer, macId, name}`. Labels and
  stable IDs only.
- `pairingState() -> String`: `{phase, code?, mac?, error?}` for the native
  compare card. `code` is the six-digit comparison (shown openly on the Mac
  too); it is UI text, not a secret.
- `acceptComparison()`, `declineComparison()`, `cancelPairing()`: the
  person's answer and cancellation. Booleans only; late answers are dropped.
- `forgetPairing(peer:)`, `resetPairings()`: record removal (reset also
  forgets the device key and cancels any attempt).

QR intake is native-only: no Expo function takes a pairing URL. The future
native scanner passes a parsed `EmbeddedPairLink` straight into
`startNativePairing(link:selectedPeer:)` (in-process; the secret is wiped in
`defer` at every scope that holds it). Typed-code (PAKE) redemption is not
offered: the UI must not offer it until a later round lands it.

Swift-only seams (for the mirror transport and the scanner; never JS):

- `SessionDialer.dial(peer:in:queue:)` — pinned TLS `appshare/1` to the
  saved fingerprint with the existing device identity (never mints a key).
  Returns `SessionDialerSession` (`connection`, `sendHello()` — kind 23 first,
  `sendFrame(kind:payload:)`, exact-once `release()`).
- `SessionDialer.openPairingChannel(link:queue:)` — pinned
  `appshare-pair/1` to the link key; the identity is created here
  (`loadOrCreate`) only after the bridge is held, just before TLS.
- `PairingExchange.run` (`NetworkPairing.run`) — kind 19 (proof_D,
  `compare: true`) → six digits → person's answer → PairCompareAnswer →
  held kind 20 (75 s) → ok / proof_M / derived-Mac-ID / 32-byte-recognition-key
  checks → save only when accepted (older Macs without `compared` save at
  once). Every failure closes the channel and saves nothing.
- The current TypeScript seam reads `NativeModules.AppShareNetwork.call`;
  the later TS binding round adapts the flat native functions to
  `{call, pairing: {pair}}`. Until then pairing stays unavailable in JS rather
  than succeeding falsely.

## Secrets

- The device key (`dev.appshare.ipad.device-key`), the one-use dial/close
  tokens and the raw QR secret never cross JavaScript and never enter a
  generic dial. Redemption runs in process; each attempt holds one bridge,
  released in `defer`, with the secret zeroed before return. The bridge wipes
  its token copy on close.
- Pairing replies, `getMacs` and `pairingState` carry public IDs/labels (and
  the openly displayed six digits) only. The module never logs a raw request,
  reply or login URL. Session dials read the identity and never mint a key;
  pairing creates it only after holding a live bridge.

## Keychain continuity (exact inputs; no root config change in this lane)

The device key resolves to the Mac-trusted key only when all of these match
the native app; a mismatch fails closed (`unavailable` group, no key found):

- iOS bundle ID: `dev.appshare.ipad` (production variant;
  `apps/mobile/app.config.ts` `variant.iosBundleIdentifier`).
- Team ID: `5H4D7574Z4` (`appleTeamId` in `app.config.ts`).
- Keychain access group entitlement: `$(AppIdentifierPrefix)dev.appshare.ipad`
  (already in `app.config.ts` `ios.entitlements["keychain-access-groups"]`).
- Info.plist `AppShareDefaultKeychainGroup` =
  `$(AppIdentifierPrefix)dev.appshare.ipad` (native
  `vendor/sill/iOSClient/Info.plist:6`). The fork's `app.config.ts` does not
  set this key yet, so `DeviceIdentity.keyGroup` currently resolves
  `unavailable` and fails closed by design.

Minimal integration handoff (for the integration owner; not applied here):

```ts
// apps/mobile/app.config.ts, ios.infoPlist:
AppShareDefaultKeychainGroup: "$(AppIdentifierPrefix)dev.appshare.ipad",
```

Dev/preview variants (`dev.appshare.ipad.dev`, `.preview`) keep their own
variant groups (isolated pairings); only production continuity matches the
native AppShare install. The simulator's missing-entitlement retry applies to
the query path only and never to creation: simulator success proves nothing
about production continuity.

## Artifact wiring (reproducible, hash-verified)

The Go engine binary is provisioned out of band and never committed
(`ios/.gitignore` covers `ios/CAppShareNetwork.xcframework/`):

```sh
cd apps/mobile/modules/appshare-network/ios
./provision-network-artifact.sh   # copies P0 output, then `shasum -a 256 -c`
```

`artifact-shasum-manifest.txt` carries the exact P0 SHA-256 values
(byte-for-byte from `network-libs/receipt.md`; the round-1 README strings
were corrupt and are superseded by this manifest). Aggregate framework
manifest: `578a312dd06ee068ad9c8d65ab84706bfd99657531764daf17356438647ff019`;
`NetworkNotices.txt` (`cedad0855c10781656ce5bc24ffb3487512da9aee429c5963a21dc18584a3642`)
stays with the P0 record.

The Swift sources compile without the binary via `canImport(CAppShareNetwork)`
and report `bridge-unavailable` until it is present.

## Proof

Bounded and offline: no real peers, no Keychain, no host contact, no device,
no signing. Pure + engine + exchange files compile with the real iPhone
Simulator SDK (`-target arm64-apple-ios17.0-simulator`, P0 framework overlay)
and execute as harnesses calling the production code: strict-ABI verdicts
(duplicate/case-variant/injected-field), canonical-request construction
against a fake engine, reply projection/redaction, framing round-trips, HMAC
proofs, full exchange success + every rejection path, and coordinator
cancel/drop behavior. Expo/Security/Network-backed production paths (live
bridge dial, TLS handshake, Keychain) are structured but unexecuted offline.
See `~/orca/tmp/appshare-mobile-070/network-apple/proof/` and
`round-2-receipt.md`.
