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
- `vendor/sill/iOSClient/SavedMacs.swift` (pin rules) -> `ios/PairedMacs.swift`
- `vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift` ->
  `ios/EmbeddedPairLink.swift`
- `vendor/sill/Sources/StreamProtocol/Pairing.swift` (`PairingProof` QR path,
  compare code) -> `ios/PairingProof.swift`
- `vendor/sill/Sources/StreamProtocol/PairingPAKE.swift` -> `ios/PairingPAKE.swift`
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
  paired, comparison hold, busy retry) -> `ios/NetworkPairing.swift`
- `vendor/sill/iOSClient/CodeScanner.swift` (`ScannerRepresentable`,
  camera-access states) + `vendor/sill/iOSClient/PairingOverlay.swift`
  (`PairingCompareView`: six-digit tiles, Codes Match / Don't Match, corner
  marks, permission copy) -> `ios/AppSharePairingScanner.swift`
  (+ `ios/AppSharePairingScannerModel.swift` state, `ios/AppSharePairingPresenter.swift`
  Route A binding). Camera frameworks (`SwiftUI`, `AVFoundation`, `VisionKit`)
  declared in `ios/AppShareNetwork.podspec` for this port.
- `vendor/sill/iOSClient/RemoteConnector.swift` (session `.session` pin,
  pairing `.pairing` pin, one address at a time, ALPN rejection, stagger /
  whole-dial deadlines) + `vendor/sill/iOSClient/EmbeddedBridgeFramer.swift`
  (proof preamble) -> `ios/SessionDialer.swift`
- `vendor/sill/Sources/SillHost/Door.swift` (kind-19 intake: 4 s / 4 KiB
  bound, one kind 20 back, then close) documents the host half.

The standard iOS production config (`dev.appshare.ipad`) sets both
`AppShareMirrorLiveEnabled` and `AppSharePairingEnabled` to true.
Development, preview and Personal Team configurations omit both flags.

The bridge reads the legacy 318 list (`Sill.savedMacs`) only when
`AppShareMirrorLiveEnabled` is true. With a usable existing device identity,
`getMacs` can include validated legacy rows in a read-only Home Mirror overlay.
It skips duplicate Mac IDs, retired rows and conflicts with Network pairings.
Each overlay row has an empty `peer` and stays out of the persistent Network
store. Bonjour names in Nearby Macs are unverified. Discovery neither
establishes trust nor authorizes a Network connection.

## Native interface (consumer seam)

Expo surface (all safe; no raw secrets, tokens or URLs cross):

- `isPairingAvailable() -> Bool`: checks synchronously for an enabled
  `AppSharePairingEnabled` flag and a nonblank `NSCameraUsageDescription`.
  It does not request camera access or present UI.
- `scanAndPair({requestId, anchorTag, mountToken?, selectedPeer?, copy?}) -> Promise<string>`:
  re-checks the gate before constructing UI or touching the camera, presents one
  fresh native screen + model per call, and resolves once with the safe
  envelope JSON (`{ok, peer, appId, macKey, environmentId}` after the
  durable save) or safe-error JSON (`{ok:false, error:<safe-code>}`). Never
  rejects; never takes a pairing URL or digits. `selectedPeer` (optional,
  node charset) fails `wrong-mac` before any byte is sent on mismatch.
  `copy` is plain strings for the known screen keys (unknown keys ignored).
- `call(request: String) -> String`: strict-scanned (`strictOp` rejects
  duplicates, `"Op"` case-variants, unexpected keys and unknown ops), then a
  canonically built native request with the fixed app-private dir and
  `role: "ipad"`; replies are projected per operation. `dial`/`close`/`serve`/
  `claimIngress`/`unserve` return `not-allowed` without touching the engine.
- `signIn(requestId: String) -> Promise<String>`,
  `cancelSignIn(requestId: String)`: native-owned interactive sign-in. JS
  names one opaque request ID, never a URL; the login URL stays native and
  only a safe phase (`connected`, `opened`, `waiting`, `cancelled`,
  `backgrounded`) or safe error returns. Cancel is synchronous and ends
  exactly that request; the browser opens only for the exact live request
  while the app is active.
- `getMacs() -> String`: JSON array of `{peer, macId, name}`. Labels and
  stable IDs only.
- `pairingState() -> String`: `{phase, error?}` for the native compare
  card. Diagnostics only. Digits, label and prompt ID stay native and never
  enter a JS-visible projection.
- `forgetPairing(peer:)`, `resetPairings()`: record removal (reset also
  forgets the device key and cancels any attempt). A forget naming the
  live attempt's peer cancels it and settles its observer `cancelled`:
  a forget beats an in-flight pair.

Each Apple Network scan requires a fresh, non-secret `requestId`. The
caller can retire that request by calling `cancelPairing(requestId)` when
its screen closes. Cancellation that wins before the save prevents it.
A completed save remains valid. A stale cancellation cannot dismiss a
replacement scan or a Wi-Fi pairing.

Both devices must approve the comparison. Only the native scanner can
submit the phone or tablet's answer. The scanner reads
the live card and its answer ID atomically (`currentCard()`), answers once
(`answerCard(prompt:accepted:)`), dismisses bound to the originating
attempt (`dismissCard(attempt:)`), and observes card and terminal pushes
per attempt (`observeCard(for:onUpdate:)` / `unobserveCard(for:)`). A
pairing started from a natively scanned link (`startNativePairing`)
resolves once through an attempt-scoped observer with the safe envelope
after the durable save, or a safe code (`cancelled` for a superseded,
forgotten or reset attempt). No raw QR, secret, token or key material
crosses; prompt authority stays native. Handlers run on the module
boundary and must hop to the UI thread — never call back synchronously.

QR intake is native-only: no Expo function takes a pairing URL. The
native scanner passes a parsed `EmbeddedPairLink` straight into
`startNativePairing(link:selectedPeer:)` (in-process; the secret is wiped in
`defer` at every scope it crosses). With `AppSharePairingEnabled` absent or false,
`scanAndPair` resolves with `pairing-unavailable` before camera or UI access.
With the flag enabled but no usable camera description, it resolves with
`camera-unconfigured`. The Add Mac home sheet also accepts the Mac's 6-digit
code after a nearby Mac is chosen, beside Scan Mac QR: `PairingPAKE` proves the
code without making it a key, and the six-digit comparison plus Trust on the Mac
still decide. The network scanner stays QR-only.

One serialized ownership boundary: every store read-modify-write (verified
save, forget, reset, load) and every UI-success publication runs on one
serial queue, fenced by the coordinator generation. A cancel/reset/forget
that lands first drops the stale outcome: no save, no success card. Lock
order is always boundary → coordinator, never the reverse; task cancellation
never runs under a lock (a diagnostic build once deadlocked there).

Swift-only cross-pod API (not part of the Expo surface):

- `SessionDialer.dial(peer:in:queue:)` — pinned TLS `appshare/1` to the
  saved fingerprint with the existing device identity (never mints a key).
  Returns `SessionDialerSession`.
- `SessionDialerSession` — `connection` (for the mirror frame loop),
  `sendHello(_:)` (kind 23 first — hello-first is enforced on the `sendFrame`
  path: any other first frame throws `helloRequired`), `sendFrame(kind:payload:)`,
  exact-once `release()` (closes the bridge and cancels the connection).
- `DialError` — `notPaired`, `bridgeUnavailable`, `identityUnavailable`,
  `tlsFailed`, `identityMismatch`, `alpnMismatch`, `timeout`, `cancelled`,
  `helloRequired`.
- `SessionDialer.openPairingChannel(link:queue:)` + `PairingChannel` stay
  internal to this pod: the pairing exchange only.

The Add Mac sheet offers scanning only when the native module exposes
`scanAndPair`, `isPairingAvailable()` returns true and the sheet has a
mounted presentation anchor. A successful save adds the Mac to Devices
without opening a coding workspace or granting control or Terminal access.
Availability says nothing about host reachability.

## Secrets

- The device key (`dev.appshare.ipad.device-key`), the one-use dial/close
  tokens and the raw QR secret never cross JavaScript and never enter a
  generic dial. Redemption runs in process; each attempt holds one bridge,
  released in `defer`, with the secret zeroed before return. The bridge wipes
  its token copy on close. Session dials read the identity and never mint a
  key; pairing creates it only after holding a live bridge, just before TLS.
- Pairing replies and `getMacs` carry public IDs/labels only. The six
  digits stay on the native card (and the open Mac screen); `pairingState`
  carries phase and safe error only. The module never logs a raw request,
  reply or login URL. Cancellation is verified to resume and reclaim
  suspended work (bridge, receive, decision) without a user tap, including a
  cancel that lands before TLS starts; a session handed to a cancelled caller
  is released, never kept. One absolute deadline covers open, the first send
  and the race, and the owned channel closes before the group join on
  decline, failure and the deadline; a compare-answer send failure keeps the
  held read (no second read) and the one bounded `busy` retry waits the
  hinted backoff (`PairingWire.busyBackoff`, 0.2–10 s) before a fresh dial.
  Key creation is gated on the attempt still being current, and a same-peer
  forget cancels the live attempt.

## Keychain continuity (exact inputs)

The device key resolves to the Mac-trusted key only when all of these match
the native app; a mismatch fails closed (`unavailable` group, no key found):

- iOS bundle ID: `dev.appshare.ipad` (production variant;
  `apps/mobile/app.config.ts` `variant.iosBundleIdentifier`), or the
  Personal Team bundle ID when `T3CODE_IOS_PERSONAL_TEAM=1`.
- Team ID: `5H4D7574Z4` (`APPLE_TEAM_ID` in `app.config.ts`).
- Keychain access group entitlement: `5H4D7574Z4.dev.appshare.ipad` for
  production (`ios.entitlements["keychain-access-groups"]` in `app.config.ts`).
- Info.plist `AppShareDefaultKeychainGroup`: the same concrete group, read by
  `DeviceIdentity.keyGroup` (`ios.infoPlist` in `app.config.ts`). The native
  AppShare app uses `$(AppIdentifierPrefix)dev.appshare.ipad`
  (`vendor/sill/iOSClient/Info.plist:6`).

Applied in `apps/mobile/app.config.ts` (one group shared by the entitlement
and Info.plist):

```ts
const iosKeychainGroup =
  APP_VARIANT === "production" && !isIosPersonalTeamBuild
    ? `${APPLE_TEAM_ID}.${iosBundleIdentifier}`
    : `$(AppIdentifierPrefix)${iosBundleIdentifier}`;
// ios.entitlements:
"keychain-access-groups": [iosKeychainGroup],
// ios.infoPlist:
AppShareDefaultKeychainGroup: iosKeychainGroup,
```

Production must be concrete: the unsigned home release
(`CODE_SIGNING_ALLOWED=NO`) does not expand `$(AppIdentifierPrefix)`, and
`HomePolicy.eligible` stays strict about the ten-character team prefix. A bare
`dev.appshare.ipad` fails closed as `unavailable`. Dev/preview variants
(`dev.appshare.ipad.dev`, `.preview`) keep their own variant groups (isolated
pairings); only production continuity matches the native AppShare install. A
Personal Team build keeps the placeholder because Xcode expands it for the
signed personal bundle. The simulator's missing-entitlement retry applies to
the query path only and never to creation: simulator success proves nothing
about production continuity.

## Artifact wiring (reproducible, hash-verified)

The Go engine binary is provisioned out of band and never committed
(`ios/.gitignore` covers `ios/CAppShareNetwork.xcframework/` and the copied
`ios/NetworkNotices.txt`):

```sh
cd apps/mobile/modules/appshare-network/ios
./provision-network-artifact.sh   # rm -rf + copy + `shasum -c` (idempotent)
```

The Apple framework is built from the network engine at `914c5ea4` with
Go 1.27.5. Pass the Apple output directory to the provisioner. The
`artifact-shasum-manifest.txt` file pins every framework file, including
the slices that report interface and peer status. The provisioner also
verifies the bundled license notices independently.

The Swift sources compile without the binary via `canImport(CAppShareNetwork)`
and report `bridge-unavailable` until it is present.

## Proof

Bounded and offline: no real peers, no Keychain, no host contact, no device,
no signing. Eleven logic files compile with the real iPhone Simulator SDK
(including the Expo adapter via Astra's Pods-overlay command and the
provisioned-simulator-slice import check), the public API compiles from a
distinct importing module, and the harness executes production code:
strict-ABI verdicts (duplicates, case-variants, injected fields,
never-reaches-engine counters), canonical-request construction
against a fake engine, reply projection/redaction, framing round-trips and
the 4097 B bound, HMAC proofs and comparison digits, the full exchange
(host-first refusals/legacy grants/declines, send-failure fallback, busy
retry bound, pre-TLS-start cancellation, never-answer deadline,
cancel/reset races, safe late results), in-memory key→certificate identity,
and coordinator lifecycle (atomic install+publish, cancellable decision,
single-use prompt ID with stale-answer rejection, atomic start, atomic
card+ID read with attempt-bound dismissal, peer retirement on terminal
outcome, generation fence). Expo/Security/Network-backed live paths (live bridge
dial, TLS handshake, Keychain I/O) are structured but unexecuted offline.
The checked-in offline fixtures live under `ios/ScannerProof/`,
`ios/PresenterProof/`, `ios/LANProof/`, `ios/LANBrowseProof/` and
`ios/LANKeepaliveProof/`; each header carries its `swiftc` build+run command.
