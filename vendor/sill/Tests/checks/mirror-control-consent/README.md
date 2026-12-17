# `mirror-control-consent`

**Checks:** The Mac-approved Mirror control wire and rule, with no display, socket or person.
A marked kind 216 is one exact ask: Mirror, explicit `control:false`, one exact display, the
current marker, no nulls or duplicates. A marker with `true`, another mode, another key or a
stale generation is refused, and the ordinary requests parse as before. Kind 2's consent is
valid only in its exact shapes, and a granted one needs the sibling live scope. The Mac's rule
admits only a live, paired, encrypted, local, unlocked, foreground Home picture it committed,
with Accessibility and capture access, no pause, no automatic control, no scope, no pending
consent or window, a pinned Space, no other local authorization surface, and the exact picture;
a grant rechecks the same tuple plus a committed pending generation, current owner and offer,
the same Space and prompt exclusion, and the one monotonic deadline, which nothing extends.
Each fact denied alone is refused, with its reason. A Stop Control by the person at the Mac is
one connection's hold: the marked ask is refused with its own reason, the hold survives a
display change and every other retirement (pause, Space, loss, prompt), another connection's
Allow is refused, and only Allow on that same connection clears it, after which control is
available again. A retirement that is not a Stop never marks the connection. The Stop outlives
the connection when the device has a pairing key: it is kept by that key in the coordinator
(`MirrorControlPolicy.StopHolds`), so a reconnect is still stopped, another device is never
affected, Allow clears only that device, removing the pairing starts it clean, and it is saved
beside the app's per-device state: a quit, an update or a Mac restart keeps it. A saved list
that cannot be read is never taken as empty: every paired device starts stopped instead.

**Compiles:** the real `Switcher.swift` (the consent wire types live beside the Mirror state they
extend), `Compatibility.swift`, `MacTerminal.swift`, `Gesture.swift`, `ScopedDivider.swift`,
`StreamMessage.swift`, `RemoteIdentity.swift`, `SillHost/HostViewerModeSession.swift` and
`SillHost/MirrorControlPolicy.swift`.

`run.sh --mutants` changes one decision at a time (the mark not set, not cleared by Allow, set by
a Space change's retirement, cleared by a display change, Allow acting on another connection, a
stopped ask admitted, the device's Stop not kept, not cleared by Allow, kept after its pairing is
removed, read for the wrong device, a saved Stop lost on reload, or an unreadable saved list
allowing every device) and requires the check to fail for each.
