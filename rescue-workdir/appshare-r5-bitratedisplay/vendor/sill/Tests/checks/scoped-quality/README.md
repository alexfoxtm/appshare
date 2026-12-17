# `scoped-quality`

**Checks:** a scoped share's settings change (kind 17) and the quality it applies (kind 16), the
live-quality lane. A rate alone restarts the capture and carries no bitrate with it; a size alone
restarts it too; a bitrate alone goes to the running encoder and restarts nothing. A pick beyond the
menu's pairs is held to the panel's range and the source display's scale, never dropped. A settings
change is permitted to the live grant's recipient on an ordinary or a Mirror grant, never to a
stranger, and never on an immutable single-window grant (whose keyframe request stays). A viewer's
scoped state does not offer the Mac's virtual display switch but shows the running value, and its
microphone is only the grant's; a host that cannot run the display refuses that field, which is why
a scoped change strips it. When the away or paired domain moves, the values pinned to the old one
are retired: the kind-16 link report pinned to a bitrate no longer shows against the new pair, and
paired is read from the trust list now rather than from the session's first answer. A Mirror's
target is the knob at the rate it runs, never the requested one. The coordinator is read as text for
the wiring: the scoped change has its virtual display stripped before the whitelist reads it, the
one kind-16 answer leaves after the target is set so it carries the new state, kind 17 needs the live
grant and the grant's permit, a pending change keeps the running display and applies only a moved
quality, an immutable single window takes none, the stream's mbps is the encoder's target (never
the per-60 knob) and is updated before the state is published, the watch keeps a same-picture
bitrate live and restarts the capture for a new rate or size without stopping the share, and select
applies a pending change or an away flip on the live share itself. Verified to fail on the lane's
two pre-fix parents (`61160f58^`: 13 cases, `9bfa490e^`: 5 cases) and its bitrate-display cases on
`4001b95b`: 6 cases.

**Compiles:** `Sources/SillHost/HostConfig.swift`, `DeviceSettings.swift`, `AwayPolicy.swift`,
`OriginPolicy.swift`, `LiveQuality.swift`, `ScopedSettings.swift` and `ScopedPublication.swift`
with StreamProtocol's `HostSettings.swift` and `StreamMessage.swift` as one module
(`module.txt`, `-package-name sill`); it reads `Sources/SillHost/StreamCoordinator.swift` as text.
