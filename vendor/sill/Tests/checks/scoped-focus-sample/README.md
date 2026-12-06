# `scoped-focus-sample`

**Checks:** The decision behind each focused-field sample on the Mac (`ScopedFocusSampler`), driven
with a fake clock, a fake window check and fake Accessibility answers: which kind 207 hint goes out
after a tap or a focus change, which reads it makes, and when it samples again. On the fast path a
Mirror editor tap sends `text` with its frame, a re-tap sends it again, a toolbar tap or a focus event
alone sends nothing, a tap on no editor sends `none` once, a secure field sends `secure`, and a window
share sends the focused editor without a tap; these traces also hold on the decision as it was before
the slow-window fix. A window check that is slow but succeeds (260 ms) still leaves the editor reads
their budget, so the tap sends one `text` before it expires. A Mirror control scope that ends during
that check, read from the real `ScopedPublication`, sends nothing. A window check or an answer that
comes after the tap's deadline sends nothing late, reads nothing more and schedules no further sample.

**Compiles:** `Sources/SillHost/ScopedFocusSample.swift` and `Sources/SillHost/ScopedPublication.swift`
with the wire types listed in `module.txt`, as one module, and this folder's `main.swift`. `run.sh
--mutants` runs `mutants.py`.
