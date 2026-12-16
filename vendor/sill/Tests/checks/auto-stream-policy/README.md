# `auto-stream-policy`

A remote Mirror opens at 1280 and 30 fps in Auto. Eight consecutive healthy readings raise
the rate and twenty raise the long edge. Three consecutive pressured readings lower Auto
limits. Idle breaks both streaks and leaves the settle window unchanged.

The check covers switching either dimension from manual to Auto, keeping explicit and
legacy choices, restarting the dwell on request, respecting the viewer's rate ceiling,
recovering after pressure and leaving home streams unchanged.

The check compiles `AutoStreamPolicy.swift`, `MirrorPressure.swift` and `FramePacing.swift` from `Sources/SillHost`.
Coordinator delivery, encoder behavior and networking need integration checks.
