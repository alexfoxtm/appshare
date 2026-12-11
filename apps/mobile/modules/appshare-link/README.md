# AppShareLink

The authenticated session transport for the AppShare mobile client. It sits
above the embedded network bridge: the bridge dial returns a one-client
loopback port and a one-use proof, and this module writes the 32 decoded proof
bytes first, completes TLS 1.3 to the Mac, verifies the pinned Mac key and then
exchanges length-prefixed JSON frames.

The iOS transport is a port of AppShare's own Apache-2.0 code:

- Sill `iOSClient/EmbeddedBridgeFramer.swift`
- Sill `Sources/StreamProtocol/RemoteTLS.swift`

The Android transport follows:

- Sill Android `protocol/src/main/kotlin/sill/protocol/Tls.kt`

Both were taken from the AppShare sources at the pinned revision and adapted to
the Expo module boundary. Sill is licensed under the Apache License, Version
2.0; the original copyright notices remain with their authors.

No JavaScript call writes a pairing record in this round. `LinkPairings` ships
its reader and an internal save, so a production `open` reports `not-paired`
until the pairing writer lands.
