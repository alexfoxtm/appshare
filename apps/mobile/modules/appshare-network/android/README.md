# appshare-network, Android

The Android half of the AppShare 0.7 network bridge (lane B1): the embedded
engine, the device identity, native QR pairing, the saved-Mac store and the
session dial seam Mirror uses.

Only `android/**` belongs to this lane. The shared `expo-module.config.json`,
`package.json`, `src/index.ts` and the iOS half are other lanes' files.

## Provenance

Ported from the AppShare host tree at
`612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02` (VERSION 0.6.2), read-only, in
`vendor/sill-android`. The host tree is Apache-2.0; its `LICENSE` and `NOTICE`
are in `third_party/sill/`.

| Ported file | Source at the pin |
| --- | --- |
| `sill/protocol/{Address,Crypto,EmbeddedNet,Identity,Json,NetAddress,OneUsePairCode,Pairing,PairingPAKE,Tls,Wire,X25519}.kt` | `vendor/sill-android/protocol/src/main/kotlin/sill/protocol/` |
| `sill/android/embedded/NativeNode.java` | `vendor/sill-android/app/src/main/java/sill/android/embedded/` |
| `sill/android/embedded/{NativeInterfaces,NetworkPaths}.kt` | `vendor/sill-android/app/src/main/kotlin/sill/android/embedded/` |

The JNI symbols are fixed by the Go engine
(`network/bridge/jni_android.go`, `interfaces_android.go`):

```
Java_sill_android_embedded_NativeNode_call
Java_sill_android_embedded_NativeInterfaces_publish
```

so those classes keep package `sill.android.embedded` and their names.

### Port notes

- `Wire.kt`: the host-payload cap table for kinds this bridge does not read
  was replaced by the generic host cap. The frame cap, the one Mirror needs,
  is unchanged. This is the only edit to a ported file.
- `DeviceKeyStore.kt` is new and deliberately drops the pinned client's
  SharedPreferences fallback for the private key. A keystore failure is an
  error, not a plaintext key.
- The engine state directory is this app's own
  `noBackupFilesDir/appshare-network`, and the store is this app's own
  `appshare-network` preferences. Nothing from the native app's `sill`
  preferences or `appshare-net` state is read: an upgrade starts unpaired.
- The device-key alias is reused only when this app really is
  `dev.appshare.android` (`DeviceIdentityPolicy`). AndroidKeyStore already
  scopes entries to the app's UID and signing identity, so no cross-app read
  is possible; other identities get their own alias.

## Interface

`AppShareNetworkModule` (class `expo.modules.appsharenetwork.AppShareNetworkModule`):

| Function | Reply |
| --- | --- |
| `call(request: String)` | JSON envelope. Only `start`, `status`, `login`, `stop`, `logout` run; anything else is `{"ok":false,"error":"not-allowed"}`. `start`/`logout` use this app's own state dir and role `android`, whatever the request carries. |
| `pair(pairingUrl: String)` | QR redemption, in-process. Success is exactly `{ok, peer, appId, macKey, environmentId}`; `peer` is the Mac's stable node id, `appId`/`environmentId` are its Mac id, `macKey` is the base64url pin. Failures are `{ok:false, error:"<safe-code>"}`. |
| `getMacs()` | `[{macID, name}]` for saved Macs. No fingerprint, node id or token. |

The Mac is saved natively only after `Pairing.pairWithLink` verified its
proof, and only when the record's `macID` is derived from the pinned key.
`dial`/`close` are not in the `call` allowlist: `SessionDialer` owns them, and
the bridge token, handle and socket stay in the native process.

## Engine slices

The `libappshare_net.so` ABIs and the Go dependency notices are P0 build
outputs, not source. Stage them from the hash-verified P0 directory (default
`~/orca/tmp/appshare-mobile-070/network-libs/android`, or
`APPSHARE_NETWORK_LIBS`):

```bash
cd apps/mobile/modules/appshare-network/android
APPSHARE_NETWORK_LIBS=.../network-libs/android ./scripts/stage-network-libs.sh
```

`network-libs.sha256` carries the P0 receipt's hashes. `--check` verifies an
existing stage. The Gradle `preBuild` task runs the stage when a source is
present; `assembleRelease`/`bundleRelease` depend on
`verifyAppShareNetworkLibs`, which fails when the slices are missing.

## Tests

`src/test` holds JVM tests only: the allowlist, QR parsing, the host's pairing
proof vectors, verified save and refusal against a loopback TLS fixture, the
dial pin and ALPN, one-release teardown and the saved-Mac store. They use no
real key, host or device.

Typed-code pairing is not offered by this module. The six-digit comparison
needs a UI line to the person and a `PairComparison` answer; that surface is
not in this lane, and a typed code without the comparison is refused by the
Mac (`Pairing.UNCOMPARED`). QR pairing is the available path.
