# `pairing-pake`

**Checks:** the typed code's PAKE (PairingPAKE): the generator is deterministic, differs by the code and by each TLS fingerprint, is never a low-order point, and is always a Curve25519 point (Elligator2), never a point of the twist, so the Mac's answer cannot narrow a code guess; X25519 is used as RFC 7748 defines it; a device and a Mac that see the same two fingerprints agree on both confirmations and the six digits; a wrong code, or a relay that shows each side a different key, agrees on neither; a low-order message is refused; changing any bound field changes the keys.

**Compiles:** every `Sources/StreamProtocol` source and `main.swift` (`build.sh`)
