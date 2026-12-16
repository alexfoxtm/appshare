# appshare-network, Android

The Android half of the AppShare 0.7 network bridge (lane B1): the embedded
engine, the device identity, native QR pairing with the six-digit comparison,
the saved-Mac store and the session dial seam Mirror uses.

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
  was replaced by the generic host cap. The frame cap is unchanged.
- `Json.kt`: a repeated object key is a parse error instead of last-wins, so
  an ambiguous engine request fails closed.
- `Pairing.kt`: the embedded QR redemption takes an optional `persist` hook
  (runs after the Mac's proof checked, before the one-use secret is finished),
  a `beforeSend` gate (re-checks the attempt immediately before proof_D
  leaves), a configurable handshake bound, and a verified grant now requires a
  non-blank Mac name and a 32-byte recognition key.
- `EmbeddedNet.kt`: `EmbeddedController.dial` takes a timeout and never leaves
  a caller blocked on an unbounded `Future.get`; a bridge that arrives after
  the deadline is closed and wiped by the engine task.
- `DeviceKeyStore.kt` is new and deliberately drops the pinned client's
  SharedPreferences fallback for the private key. A keystore failure is an
  error, not a plaintext key.
- The engine state directory is this app's own
  `noBackupFilesDir/appshare-network`, and the paired-Mac records are a
  no-backup file in it. Nothing from the native app's `sill` preferences or
  `appshare-net` state is read: an upgrade starts unpaired.

## Interface

`AppShareNetworkModule` (class `expo.modules.appsharenetwork.AppShareNetworkModule`),
aligned with the Apple A1 surface:

| Function | Reply |
| --- | --- |
| `call(request: String)` | JSON envelope. Only `start`, `status`, `login`, `stop`, `logout` run, each with only its own fields; anything else is `{"ok":false,"error":"not-allowed"}` and an unexpected field is `invalid-request`. `start`/`logout` use this app's own 0700 state dir and role `android`, whatever the request carries. Management replies are acknowledgements; `status` carries the real state. |
| `getMacs()` | JSON `[{peer, macId, name}]`. No fingerprint, token or handle. |
| `pairingState()` | JSON `{phase, code?, mac?, error?, attempt?}`. Phases `idle`, `waiting`, `comparing`, `failed`, `succeeded`. `attempt` is the non-secret id the native prompt is bound to. |
| `forgetPairing(peer: String)` | `{"ok":true}` or `{"ok":false,"error":"storage"}`, durable. |
| `resetPairings()` | Clears the records and forgets the device key, after cancelling attempts and pending dials. |

There is **no** JS `acceptComparison`, `declineComparison` or `cancelPairing`.
The native scanner/confirmation screen owns the votes, as on Apple:

```kotlin
// Native-only, in-process (NetworkRuntime):
NetworkRuntime.startNativePairing(context, invite, selectedPeer) // Boolean
fun acceptComparison(attemptId: Long): Boolean
fun declineComparison(attemptId: Long): Boolean
fun cancelPairing(attemptId: Long? = null): Boolean
fun dialSession(peer: String): DialedSession   // Mirror's seam
```

The scanner parses the QR into `NetworkPairInvite` (the secret is wiped after
the attempt), shows the confirmation, and passes the selected peer. The
confirmation screen reads `pairingState()` and answers with the `attempt` id it
displayed. No Expo function takes a pairing URL, secret or provisional
confirmation.

## Pairing lifecycle

`PairingCoordinator` owns the single active attempt on its own
`appshare-pairing` executor, off Expo's shared async queue:

1. A scanned invite starts `waiting`; the exchange dials the selected node
   with the attempt's remaining deadline and creates the device key only after
   a live bridge is held, under the attempt lock.
2. Kind 19 goes out with `compare: true`. The Mac's expected proof gives the
   six digits; the card shows `comparing`.
3. The host may refuse immediately, grant at once (an older Mac without
   `compared` still saves), or hold its answer until both people vote. The
   reader stays on the socket while the person decides.
4. Codes Match writes the second kind 19; Don't Match closes the connection.
   One deadline (120 s, covering the blocked open and the host hold) and one
   cancel path close it exactly once.
5. A grant saves only inside the attempt fence: the recorded decision vetoes,
   the answer is sealed, ownership is checked, the write is durable, and
   success is published before the lock is released. A cancel, deadline,
   supersede, stop, logout or reset that wins first leaves no save and no
   success card.

## Identity and storage

- Session dials read an existing key only. A missing key (a restore from
  backup) is `identity-unavailable`, never a newly minted key.
- Pairing creates the key only after the bridge is held, and reads it back.
- AndroidKeyStore entries live in each package's own namespace. The native
  alias is reused for production `dev.appshare.android`, and for the genuine
  same-app `dev.appshare.android.debug` upgrade signed by the saved 318
  signer (`179ea8d4…7a88`, the signer of the built 319 upgrade APK).
  Preview/development packages are isolated with their own alias.
- Paired-Mac records are in `noBackupFilesDir`, written atomically, synced
  and read back. A record needs a derived Mac id, a stable node, a name and a
  32-byte recognition key; a new pin on a saved node is refused until it is
  forgotten. An unreadable store fails closed instead of reading empty; only
  an explicit reset clears it.

## Android API floor

The pinned native client requires API 30 (TLS 1.3 and ALPN on `SSLSocket`).
This module also touches `PackageInfo.signingInfo` (API 28) and
`java.nio.file` (API 26), but it does not attempt a partial path on 24-29:
below 30 every Expo function answers `unsupported-os`, and native runtime
acquisition and scanner intake throw `NetError("unsupported-os")` before
constructing the runtime, key store or preferences. `AndroidSupport.MIN_SDK = 30`
and the app's own `minSdkVersion` stays 24.

## Engine slices

The P0-built `libappshare_net.so` slices and Go dependency notice are read
from `~/Library/Application Support/AppShare/artifacts/network-libs/android` by default. Use
`APPSHARE_NETWORK_LIBS` to select a different input directory.
`network-libs.sha256` pins the exact engine files and their hashes.

| Mode | Packaging behavior |
| --- | --- |
| `auto` (default) | Stage the full verified set when the source exists. An absent source produces an empty stage. |
| `required` | Require the full verified set and a slice for every requested `reactNativeArchitectures` ABI. |
| `none` | Produce an empty stage. |

Use the `appshareNetworkLibs` Gradle property or `APPSHARE_NETWORK_LIBS_MODE`
to select a mode. In an Android project where Network is registered, run the
same checks as packaging from the Android Gradle root:

```bash
./gradlew :appshare-network:verifyAppShareNetworkLibsRelease -PappshareNetworkLibs=required
```

Gradle owns both generated source directories under
`build/generated/appshareNetwork/<variant>/`. Every packaging run validates
the variant's static JNI and asset directories, including paths with
symlinks. If the check finds an old engine file, remove it manually.
On Gradle 9.4.1, the concurrency fixture observed the checkout-local lock
remaining held during AGP's JNI merge. A second invocation for this module
fails while the lock is held. Run Gradle from the checkout's physical path.
The supplied P0 files and static source directories are read-only inputs.

## Android Expo registration

The product `expo-module.config.json` registers Apple and Android
(`platforms: ["apple", "android"]`; the Android module is
`expo.modules.appsharenetwork.AppShareNetworkModule`). Android autolinking,
pairing activation, consent policy, artifact provisioning and the production
ABI decision are separate release gates.

With the module registered, the Network package's application startup
listener prepares the Galaxy Home route only on API 34 or newer with
`AppShareMirrorLiveEnabled` set.

## Tests

`src/test` holds JVM tests only: the call allowlist and field rules, strict
JSON, QR parsing and expiry, the host's pairing proof and PAKE vectors, the
exchange boundary (comparison requested, accept, early refusal, legacy grant,
decline, missing recognition key, one-use, a retired blocked open), coordinator
ownership (supersede, stale prompt, cancel, deadline on a blocked open,
durable-write failure, early decline, forget/reset), the dial pin/ALPN,
one-release teardown, a deadline during the engine dial, existing-identity-only
dialing, the saved-Mac store and the API floor. They use no real key, host or
device.
