# `mirror-space-switch`

**Checks:** The approved phone's Space switch under Mirror control, with no display, socket or
person. The offer's `consentSwitch` marker is 1 or absent, and rides only a granted consent with
its live scope. The kind 28 request is exact: 512 bytes at most, keys exactly `gesture`, `space`,
`spaceRevision` and `scopedWindowSwitch`, the `selectSpace` gesture, a canonical positive desktop,
a lowercase UUID revision and the live scope; every other gesture, key, type or scope is refused.
A switch may start only under the full live grant, on the current offer revision, for a listed
desktop that is not current, with no switch running; a refusal leaves control as it is. It may
resume control only if the AX switch succeeded, the fresh read names the asked desktop, the
desktop list is otherwise unchanged and exactly its own one transition happened, and the same
connection, picture epoch, display, bounds, lock, foreground, pairing, Accessibility, capture
access and owner still hold, with no local prompt, the consent still suspended for the same
request and nothing of the old scope left, within ten seconds. Each fact denied alone is refused,
with its reason. The session suspends a grant into a pending consent with the same request, one
at a time, resumes only that request, and clears the suspension with the consent. A Stop naming
the list from before the switch is refused and leaves the suspension, so the switch can still
resume; a Stop naming the new list ends it.

**Compiles:** the real `Switcher.swift`, `Gesture.swift`, `ScopedDivider.swift`,
`StreamMessage.swift`, `Compatibility.swift`, `MacTerminal.swift`, `RemoteIdentity.swift`,
`SillHost/MirrorControlPolicy.swift`, `SillHost/MirrorSpaceSwitchPolicy.swift` and
`SillHost/HostViewerModeSession.swift`.
