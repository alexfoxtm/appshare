# `scoped-audio`

**Checks:** AppShare's one-window share sends the approved app's sound (kind 43) only to the grant's
recipient, only while that grant includes the app's sound and the recipient listens (kind 204) under
that very grant. Listening never carries over to a new grant, a revoke, or Stop. A new listen gets a new
serial, so the server sends the format again. A hello without `scopedAudio` 1 and AAC-ELD stays silent.
The new fields round-trip, and an old `{}` format still decodes.

**Compiles:** `ScopedPublication.swift`, the real stream message kinds and `Audio.swift`. It uses
synthetic identities only and no real sound.
