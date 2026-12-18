# `scoped-divider`

**Checks:** The live drag of a one-window share's divider (`Hello.scopedDivider`, `WindowList.scopedDivider`, kind 205):
the frozen JSON keys and phase labels of `ScopedDivider` and `ScopedDividerDrag`, unknown keys ignored and an unknown
phase, a missing key, a non-lowercase UUID, a non-finite or out-of-range number refused, the half-open rectangle and its
slack; what counts as a verified left-sidebar divider (thin, tall, in the window, a finite value in a movable range, the
sidebar from the window's left edge to the bar at that width with points of slack, and the grab point on the bar); the
normalized rectangle rounded to a ten-thousandth and relative to the window's origin; the pointer clamped to the
divider's range and the window, horizontal only, and its corridor; and one stroke: no press before the slop (a tap or a
push against the limit is never a click), down at the grab point then drags, release on `end`, drag back and release on
`cancel` (only when not already at the grab point), a late step released without moving, a stroke expiring after a
second without a step, after thirty seconds with them, or when the clock goes back, steps of another token, stroke or
anchor ignored, a repeated `begin` for the same stroke ignored, an anchor outside the rectangle refused up to the
numerical slack, a malformed step or invalid descriptor refused, and a new `begin` releasing the old without restoring.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/scoped-divider/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `Sources/SillHost/ScopedDividerStroke.swift`, `Sources/StreamProtocol/ScopedDivider.swift`.
