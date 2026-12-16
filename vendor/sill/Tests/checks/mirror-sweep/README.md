# `mirror-sweep`

**Checks:** the once-a-second Mirror pressure sweep: that StreamServer schedules its sweep timer every second, samples each admitted Mirror viewer once per sweep (after the credit second closes and before its counters reset), keeps the sampler when a sweep cannot admit the picture (a lock, foreground or publication flicker must not discard an ACK), and resets it only for a new picture generation or stream; that StreamCoordinator hands each reading to the Auto policy once and applies the caps only when they change; and, with the real `ViewerCredit`, `MirrorPressure` and `AutoStreamPolicy`, a per-second run where three bad seconds fall to 24 fps and 1280 and 28 healthy seconds after the fall raise the rate back to 30.

**Compiles:** `Sources/SillHost/FramePacing.swift`, `Sources/SillHost/MirrorPressure.swift` and `Sources/SillHost/AutoStreamPolicy.swift` with `main.swift`; reads `Sources/SillHost/StreamServer.swift` and `Sources/SillHost/StreamCoordinator.swift` as text.

The server itself needs Network.framework and the whole host, so a pure check cannot instantiate it: the cadence wiring is asserted on its text, and the per-second path is run with the host's real types.
