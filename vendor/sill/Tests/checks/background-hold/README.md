# `background-hold`

**Checks:** the reconnect hold in `claimBackgroundHold` (`Sources/SillHost/StreamCoordinator.swift`,
issue #146): the hold is not canceled before ScreenCaptureKit lists the window; a failed or
not-yet-listed lookup, and a refused grant, keep it and tell the device the window could not be
resumed; a miss leaves the generation a later hello claims under untouched; a successful grant
clears it; and a claim whose hold expired or was replaced publishes nothing. The source is read as text, so `mutants.py` runs the same assertions on a one-line-mutated
copy.

**Compiles:** nothing: `check.py` (Python) reads `Sources/SillHost/StreamCoordinator.swift`.
