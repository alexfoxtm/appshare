# `auto-stream-policy`

**Checks:** a remote Mirror opens at 1280 and 30 fps in Auto. Eight consecutive healthy
readings raise the rate and twenty raise the long edge. Three pressured readings lower Auto
limits, even when a request or an idle second comes between them; idle breaks the good streaks
and leaves the settle window unchanged, and only a healthy second clears the fall's clock.
The check covers switching either dimension from manual to Auto, keeping explicit and legacy
choices, restarting the dwell on request, respecting the viewer's rate ceiling, recovering
after pressure and leaving home streams unchanged.

**Compiles:** `Sources/SillHost/FramePacing.swift`, `Sources/SillHost/MirrorPressure.swift` and
`Sources/SillHost/AutoStreamPolicy.swift` with `main.swift`. Coordinator delivery, encoder
behavior and networking need integration checks (`mirror-sweep` reads that wiring as text).
