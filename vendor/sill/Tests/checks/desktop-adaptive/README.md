# `desktop-adaptive`

**Checks:** the plain Desktop's adaptive test setting (`DesktopAdaptive`): turning the gate on makes it at the ceiling, turning it off flushes the pending picture before the gate is replaced, and an unchanged setting leaves the gate alone; the viewer ceiling from the connected clients' rates on a plain viewport's enter and leave (the slowest client, back up when it leaves, nil when none said, held to the stream's 24 to 120), moving the ceiling without replacing the gate; and that the pending picture really is handed over by the flush step, not just a deadline.

**Compiles:** `Sources/SillHost/DesktopAdaptive.swift` with `Sources/SillHost/AdaptiveFrameGate.swift`. ScreenCaptureKit, the real viewport path and encoder behavior remain integration checks.
