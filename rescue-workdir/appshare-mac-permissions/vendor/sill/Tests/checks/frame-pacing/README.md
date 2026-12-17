# `frame-pacing`

**Checks:** Frame queue age, first and recovery keyframes, the away byte budget, request spacing, and drain and memory limits. Adapted from Saffsanity/sill#432. For a home viewer without credit, the loss that remains of Saffsanity/sill#442: deltas follow a keyframe too large for the socket buffer to hide, a keyframe still being taken is not late for its own size, and a one-off loss repeats its request once early. Those three rules are checked one decision at a time, and in a model of one connection in virtual time (a byte rate, a buffer the host cannot see, a frame clock, StreamServer's steps around the real rules) that prints, for each case, frames a second, frame age, requests a second, the longest gap and the largest queue. The figures the model is held to are the same model's with FramePacing at AppShare `8521c6bd`. `run.sh --mutants` removes or loosens each rule in turn.

**Compiles:** `Sources/SillHost/FramePacing.swift` and `main.swift` together with `swiftc`.
