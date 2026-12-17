# `mirror-pressure`

**Checks:** Whether a Mirror viewer reads as under sustained pressure or as delivering healthily again, from the evidence its per-client frame pacing and viewer credit already keep: two seconds of backlog (the oldest frame's wait, the time cap), withheld frames, a needed keyframe, stale video, a measured congested link, or a confirmed credit window that is behind. It also checks what must not report: a still picture (idle is not health and never clears congestion), a drop whose queue emptied, a frame still queued, a first keyframe still owed, unconfirmed credit, a second reading in the same second, and a streak carried across a new Mirror generation.

**Compiles:** `Sources/SillHost/MirrorPressure.swift` and `main.swift` together with `swiftc`.

**Mutants:** `run.sh --mutants` changes each rule in turn (backlog, the time cap, withheld frames, recovery, stale video, measured congestion, confirmed credit, both sustained thresholds, idle, the once-a-second guard, the generation reset and the three health conditions) and every mutant must fail the check.
