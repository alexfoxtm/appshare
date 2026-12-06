# `scoped-focus-sample`

**Checks:** The decision behind each focused-field sample on the Mac (`ScopedFocusSampler`), driven
with a fake clock, a fake window check and fake Accessibility answers: which kind 207 hint goes out
after a tap or a focus change, which reads it makes, and when it samples again. On the fast path a
Mirror editor tap sends `text` with its frame, a re-tap sends it again, a toolbar tap or a focus event
alone sends nothing, a tap on no editor sends `none` once, a secure field sends `secure`, and a window
share sends the focused editor without a tap; these traces also hold on the decision as it was before
the slow-window fix, except that a retry after the tap expired now reads nothing. A window share and a
Mirror sample started by a focus notification keep the budget from the sample's start, window check
included (a 20 ms check, a 222 ms context read and a 12 ms focus read send `none`, as before). A
window check that is slow but succeeds (260 ms) still leaves a pending tap's editor reads their budget,
so the tap sends one `text` before it expires. A Mirror control scope that ends during that check,
read from the real `ScopedPublication`, sends nothing. A window check, an answer or an admission check
that ends after the tap's deadline sends nothing late, reads nothing more and schedules no further
sample. A tap's hint carries the tap's deadline, which `ScopedTapDeadline` (the network queue's send
point uses it) refuses once passed; other hints carry none. A retry that comes after its tap expired
sends nothing (a secure field focused meanwhile included), and a focus notification still does. The
`none` for a tap released over no admitted window carries the same deadline as a tap the sampler handles
then (`ScopedTapDeadline.forTap`), so the send point drops it once passed. A hint the send point drops
for its deadline is reported back (`ScopedTapDeadline.admits`) and counts as never sent, and the report
asks the observer for a sample of its own. The report reaches the main actor after the drop, so a
focus notification's sample can run first and skip the same state; the report's sample still sends
the Mac's `secure` or `none`, untimed, so the viewer leaves `text`, with or without a notification. That
sample never sends a dropped `text` late, which still needs a live tap. A hint delivered in time is not
sent again, and a drop reported after a later hint asks for nothing and changes nothing.

**Compiles:** `Sources/SillHost/ScopedFocusSample.swift` and `Sources/SillHost/ScopedPublication.swift`
with the wire types listed in `module.txt`, as one module, and this folder's `main.swift`. `run.sh
--mutants` runs `mutants.py`.
