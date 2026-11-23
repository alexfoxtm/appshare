# `scoped-divider`

**Checks:** The live drag of a one-window share's divider (`Hello.scopedDivider`, `WindowList.scopedDivider`, kind 205):
the frozen JSON keys and phase labels of `ScopedDivider` and `ScopedDividerDrag`, unknown keys ignored and an unknown
phase, a missing key, a non-lowercase UUID, a non-finite or out-of-range number refused; what counts as a verified
left-sidebar divider (thin, tall, in the window, value in a movable range, the sidebar from the window's left edge to the
bar at that width, the grab point on the bar); the pointer clamped to the divider's range and the window, horizontal
only; and one stroke: no press before the slop (a tap or a push against the limit is never a click), down at the grab
point then drags, release on `end`, drag back and release on `cancel`, a late step released without moving, steps of
another token, stroke or anchor ignored, an anchor outside the rectangle refused, and a new `begin` releasing the old.

**Compiles:** `Sources/SillHost/ScopedDividerStroke.swift`, `Sources/StreamProtocol/ScopedDivider.swift`.
