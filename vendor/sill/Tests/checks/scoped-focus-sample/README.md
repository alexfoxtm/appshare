# `scoped-focus-sample`

**Checks:** The decision behind each focused-field sample on the Mac (`ScopedFocusSampler`), driven
with a fake clock, a fake window check and fake Accessibility answers: which kind 207 hint goes out
after a tap or a focus change, which reads it makes, and when it samples again. On the fast path a
Mirror editor tap sends `text` with its frame, a re-tap sends it again, a toolbar tap or a focus event
alone sends nothing, a tap on no editor sends `none` once, a secure field sends `secure`, and a window
share sends the focused editor without a tap. A later release that did not identify that editor, `ScopedFocusSampler.tap(identifiesEditor: false)`, does not publish another text hint on a window share or on Mirror, even when the point is inside the editor. These traces also hold on the decision as it was before
the slow-window fix, except that a retry after the tap expired now reads nothing. A window share keeps
the budget from the sample's start, window check included (a 20 ms check, a 222 ms context read and a
12 ms focus read send `none`, as before). Every Mirror sample budgets its editor reads after its window
check: a check that is slow but succeeds (260 ms) still leaves a pending tap's reads their budget, so
the tap sends one `text` before it expires, and a focus notification while the person types sends no
`none` that would close the keyboard; a password field focused then still sends `secure`. A Mirror
control scope that ends during that check,
read from the real `ScopedPublication`, sends nothing. A window check, an answer or an admission check
that ends after the tap's deadline cannot publish a hint for that tap. A pending focus notification
can still read the current state after expiry and report a password field or loss of focus. A tap's hint carries the tap's deadline, which `ScopedTapDeadline` (the network queue's send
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

The observer uses one timer for the Mirror tap retry and the settled focus check. A new tap starts a
100 ms wait. During that tap, a focus notification schedules its own settled read and preserves the
next tap retry. The retry cadence accounts for actual read time and excludes timer wake-up delay.
When the next regular retry would exceed the deadline, the host makes a final check if time permits.
A focus change after that final check can request an immediate read while the tap is still valid.
That immediate read keeps a sample already due before the tap expires. If it finds no usable frame,
the earlier sample still runs while the tap is valid, and the newer notification keeps its own
settled check. The tap's deadline does not move.
App Windows keeps its 100 ms focus debounce. An older hint's drop report that lands while a newer edit tap's
sample waits leaves that sample at its time (102 ms after the tap), so the tap's `text` goes out before
its deadline; under 29f33c5d the report restarted the wait and the tap sent nothing. A drop report with
nothing waiting samples once and resends the Mac's `secure`; one that lands while a retry waits turns it
into an ordinary sample at the same time. The Mirror window the observer reads (`ScopedProvedWindow`) is
proved once and validated once per sample; an element that stops validating is proved again, and a new
proof counts only once it validates too.

A tagged Mirror release (`ScopedFieldTap.mirrorGeneration`) is echoed only by the `text` hint that this
release finds in an editor: each editor tap's `text` carries its own token on the wire, an untagged tap's
carries none, a toolbar release that lands before an earlier editor release is sampled replaces that
earlier token, and `none` carries no token (kind 207 also refuses one on `none` or in upper case).

**Compiles:** `Sources/SillHost/ScopedFocusSample.swift` and `Sources/SillHost/ScopedPublication.swift`
with the wire types listed in `module.txt`, as one module, and this folder's `main.swift`. `run.sh
--mutants` runs `mutants.py`.
