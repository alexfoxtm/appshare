# `mic-trust`

**Checks:** the phone microphone trust (`Sources/SillHost/MicrophoneGrant.swift`, with `PairedDevice.microphoneGrant` in the trust list, `Sources/SillHost/HostIdentity.swift`): pairing is the only permission (#488), so a key on the trust list is granted with no stored grant or write and an unpaired key gets nothing; a stored grant can still be allowed and revoked without unpairing, a failed or stale save changes nothing, a replacement pairing starts untrusted, and a trust list from before the field decodes and re-encodes byte for byte.

**Compiles:** `Sources/SillHost/MicrophoneGrant.swift` and `Sources/SillHost/HostIdentity.swift`, with StreamProtocol's sources as one module (`-package-name sill`).
