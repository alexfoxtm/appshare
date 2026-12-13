# Embedded network handoff (Android)

AppShare Network on Android is one process-wide node. The Go library is `libappshare_net.so`. Java class `sill.android.embedded.NativeNode` has `load()` and `static native String call(String)`. Call both off the main thread. `sill.android.embedded.NativeInterfaces` is owned by the interface worker (`start(): Boolean`, `stop()`, idempotent). `EmbeddedHub` is the only caller: `NativeNode.load()`, then `NativeInterfaces.start()`, then `{"op":"start","dir":"<noBackupFilesDir>/appshare-net","role":"android"}`. A false `start()` does not start the engine. `stop()` runs after engine stop, logout, or a rejected start.

Logout from this app is `{"op":"logout","dir":"...","role":"android","remoteRevoked":false}`. `{"op":"stop"}` keeps the account. Dial returns `token` (64 lowercase hex). `LoopbackDial.open` writes those 32 bytes to `127.0.0.1` and wipes them. The handle is not an identity. Do not log the token, the login URL, or the ephemeral port.

## QR owner

Scanner and parser stay in the QR activity. MainActivity calls:

```kotlin
NetworkPairScanner.intent(context, selectedNodeID: String): Intent
NetworkPairScanner.takeResult(data: Intent?): NetworkPairQr?   // only after RESULT_OK
qr.nodeID: String
qr.pair(selectedNodeID: String, controller: EmbeddedController, identity: DeviceIdentity, deviceName: String, model: String?): Pair<PairedMac?, PairResult>
qr.close()   // cancel, stale selection, or a peer that is no longer eligible
```

Package for the call site: `sill.android.embedded`.

`qr.pair` must run off the main thread and off the `appshare-net` executor (`EmbeddedController.dial` waits on that executor). It dials with `controller`, then:

```kotlin
Pairing.pairWithLink(bridge: NetBridge, identity: DeviceIdentity, deviceName: String, model: String?, link: PairLink): Pair<PairedMac?, PairResult>
```

That overload writes the bridge preamble, checks `link.fingerprint` in TLS, and only then sends the HMAC of `link.secret`. It does not release `bridge` and does not keep the secret. `qr.pair` releases the bridge, including when pairing throws. MainActivity then stores `nodeID` and the fingerprint from the returned `PairedMac`. It does not put the secret in an Intent, a URL, or a log.

Typed-code fallback uses the same bridge rule: `Pairing.ask(bridge, ...)`, `Pairing.pairWithCode(bridge, ..., pin)`, `Pairing.cancel(bridge, ...)`. The activity releases those bridges. Each call is a new dial.

LAN `pairWithLink(host, port, ...)` is unchanged and refuses `.ts.net`, `100.64.0.0/10`, and `fd7a:115c:a1e0::/48`. Embedded handshakes use a 20s budget. LAN dials stay at 10s.

`appshare://pair` is the only external pairing intent. `appshare://network-pair` is scanned by the unexported in-app camera activity. Do not register that host in the manifest. Opening the scanner stops the embedded node in `MainActivity.onStop`, the same as leaving the app. A scan result is an in-memory `NetworkPairQr` for the selected peer, with a short expiry. Redeem it only once this activity is in the foreground and status is `running`, then verify the key and dial a fresh bridge. A later session dials again. Cancel, a different peer, expiry, or a real background drop the offer.
