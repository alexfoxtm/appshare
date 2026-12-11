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
  was replaced by the generic host cap. The frame cap, the one Mirror needs,
  is unchanged.
- `Json.kt`: a repeated object key is a parse error instead of last-wins, so
  an ambiguous engine request fails closed.
- `Pairing.kt`: the embedded QR redemption takes an optional `persist` hook
  that runs after the Mac's proof checked and before the one-use secret is
  finished, and a verified grant now requires a non-blank Mac name and a
  32-byte recognition key.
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
| `call(request: String)` | JSON envelope. Only `start`, `status`, `login`, `stop`, `logout` run, each with only its own fields; anything else is `{"ok":false,"error":"not-allowed"}` and an unexpected field is `invalid-request`. `start`/`logout` use this app's own state dir and role `android`, whatever the request carries. Management replies are acknowledgements; `status` carries the real state. |
| `getMacs()` | JSON `[{peer, macId, name}]` for saved Macs. No fingerprint, token or handle. |
| `pairingState()` | JSON `{phase, code?, mac?, error?}`. Phases `idle`, `waiting`, `comparing`, `failed`, `succeeded`. The six digits are shown openly on the Mac too; they are not a secret. |
| `acceptComparison()`, `declineComparison()`, `cancelPairing()` | Booleans. The socket write runs on a dedicated answer thread, never the JS thread. Late answers are dropped once the attempt is sealed. |
| `forgetPairing(peer: String)` | `{"ok":true}` or `{"ok":false,"error":"storage"}`, durable. |
| `resetPairings()` | Clears the records and forgets the device key, after cancelling any attempt. |

QR intake is native-only. No Expo function takes a pairing URL: a native
scanner parses the code and calls
`NetworkRuntime.startNativePairing(invite, selectedPeer)` in-process. That
seam is the consent boundary (the native screen asks "Pair with this Mac?"
first), checks the selected peer and the invite's 90 s expiry, holds one
active attempt and wipes the secret after it. Typed-code pairing is not
offered: it needs the comparison line this lane now has, but a code-entry
surface is not in it.

## Pairing lifecycle

`PairingCoordinator` owns the single active attempt on its own
`appshare-pairing` executor, off Expo's shared async queue:

1. A scanned invite starts `waiting`; the exchange dials the selected node and
   creates the device key only after a live bridge is held.
2. Kind 19 goes out with `compare: true`. The Mac's expected proof gives the
   six digits; the card shows `comparing`.
3. The host may refuse immediately, grant at once (an older Mac without
   `compared` still saves), or hold its answer until both people vote. The
   reader stays on the socket while the person decides.
4. Codes Match writes the second kind 19; Don't Match closes the connection.
   One deadline (75 s) and one cancel path close it exactly once.
5. A grant saves only inside the attempt fence: seal the answer, check
   ownership, write durably, publish success. A cancel or deadline that wins
   first leaves no save and no success card.

## Identity and storage

- Session dials read an existing key only. A missing key (a restore from
  backup) is `identity-unavailable`, never a newly minted key.
- Pairing creates the key only after the bridge is held, and reads it back.
- AndroidKeyStore entries live in each package's own namespace. The native
  alias is reused for production `dev.appshare.android`, and for the genuine
  same-app `dev.appshare.android.debug` upgrade signed by the saved 318
  signer. Preview/development packages are isolated with their own alias.
- Paired-Mac records are in `noBackupFilesDir`, written atomically and
  synced. A record needs a derived Mac id, a stable node, a name and a
  32-byte recognition key; a new pin on a saved node is refused until it is
  forgotten.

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
existing stage. Gradle stages before `preBuild`, and every consuming packaging
path (`merge*JniLibFolders`, `merge*Assets`, `package*Assets`, `bundle*Aar`)
depends on `verifyAppShareNetworkLibs`, which checks all three hashes, not
just the file names.

## Combined Expo registration (handoff; A1 owns the file)

The shared `apps/mobile/modules/appshare-network/expo-module.config.json` must
list both platforms. This lane does not edit it:

```diff
-{
-  "platforms": ["apple"],
-  "apple": {
-    "modules": ["AppShareNetworkModule"],
-    "podspecPath": "ios/AppShareNetwork.podspec"
-  }
-}
+{
+  "platforms": ["apple", "android"],
+  "apple": {
+    "modules": ["AppShareNetworkModule"],
+    "podspecPath": "ios/AppShareNetwork.podspec"
+  },
+  "android": {
+    "modules": ["expo.modules.appsharenetwork.AppShareNetworkModule"]
+  }
+}
```

Autolinking and JNI loading are not claimed verified here: the module compiled
inside the generated Android project with a temporary local registration, but
the merged config and a packaged APK remain integration checks.

## Tests

`src/test` holds JVM tests only: the call allowlist and field rules, strict
JSON, QR parsing and expiry, the host's pairing proof and PAKE vectors, the
exchange boundary (comparison requested, accept, early refusal, legacy grant,
decline, missing recognition key, offline peer), coordinator ownership
(supersede, cancel, deadline, durable-write failure, early decline), the dial
pin/ALPN and one-release teardown, existing-identity-only dialing, and the
saved-Mac store. They use no real key, host or device.
