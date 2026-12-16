# `auto-stream-timeline`

**Checks:** the parts of a remote Mirror's Auto policy the `auto-stream-policy` check does not cover: several viewers driven on one interleaved timeline end exactly where each viewer's solo run ends (and diverge three ways), idle split between healthy seconds never promotes, idle during the settle window does not spend it, a legacy rate holds through raise, fall, idle and recovery, an explicit edge survives a fall and a long idle, a toggle discards the interrupted streak and level (the 19/20 fresh-evidence boundary), a one-dimension toggle keeps the other dimension's settle debt, and one viewer's toggle resets only that viewer.

**Compiles:** `Sources/SillHost/AutoStreamPolicy.swift` with `Sources/SillHost/MirrorPressure.swift` (for `Reading`) and `Sources/SillHost/FramePacing.swift` from `Sources/SillHost`.
