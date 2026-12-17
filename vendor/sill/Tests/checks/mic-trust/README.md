# `mic-trust`

**Checks:** the phone microphone grant (`Sources/SillHost/MicrophoneGrant.swift`, with `PairedDevice.microphoneGrant` in the trust list, `Sources/SillHost/HostIdentity.swift`): one grant per pairing identity in the protected store the pairing already uses, the first arm asking once and later arms not, a grant for one device trusting no other, a failed or stale save granting nothing, revoke keeping the device paired but asking again next time, a replacement pairing starting untrusted, and a trust list from before the field decoding and re-encoding byte for byte.

**Compiles:** `Sources/SillHost/MicrophoneGrant.swift` and `Sources/SillHost/HostIdentity.swift`, with StreamProtocol's sources as one module (`-package-name sill`).
