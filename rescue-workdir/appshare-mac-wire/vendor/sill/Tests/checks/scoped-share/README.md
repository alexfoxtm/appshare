# `scoped-share`

**Checks:** Pending consent publishes nothing. An active grant serves one recipient and one
publication generation. Catalog, video, and clipboard use that generation, and control, clipboard,
and microphone each require their grant. Stop and replacement reject stale work.
A waiting session's list can carry window titles only on the same connection, only while the Mac
is unlocked and the session is not revoked, and only while its offer is live. The locked or empty
list always goes.

**Compiles:** `ScopedPublication.swift` and the real Sill stream message definitions.

The sibling preview preference (kind 214) needs the live grant's recipient, never `control` —
the bar of the picture (kind 213) it enables, which needs the live grant plus its generation.
The single-window and Mirror branches refuse the preference, so it cannot open previews outside
the ordinary one-window share. `macInfo` is never a publication decision: the connection-level
`send(_:to:)` path, with its own route and lock fences, is its only crossing.
