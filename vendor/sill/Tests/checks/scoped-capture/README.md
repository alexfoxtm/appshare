# `scoped-capture`

**Checks:** Scoped capture uses the supplied deadlines and ordinary capture uses the 5-second
start and 3-second stop defaults, including when start blocks and stop never calls its completion.
Duplicate completions resume each wait once.
A start that succeeds after its deadline retires its old stream, while a successor stream stays
active. The fixture verifies both the initial timeout retirement and the late-success retirement.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/scoped-capture/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `ScopedCaptureLifecycle.swift` with a synthetic capture stream, plus the pure
`CaptureRestart.swift` rule for the ordinary capture. The fixture uses no
ScreenCaptureKit session, real windows, audio, identities, or system permission prompts.

**Also checks:** the restart rule's cause classification (including a bounded call that never
answered), the six-try schedule with its recount, giving up all three ways, picks ending the
plan, locks and empty rooms selecting nothing, and the no-display wait with its display-change
rescue.

**Run:** From `vendor/sill`, run `Tests/checks/scoped-capture/run.sh`. The full suite also runs it
through `Tests/checks/run-all.sh`.
