# `scoped-focus-sample`

**Checks:** The decision behind each focused-field sample on the Mac (`ScopedFocusSampler`), driven
with a fake clock, a fake window check and fake Accessibility answers: which kind 207 hint goes out
after a tap or a focus change, which reads it makes, and when it samples again. A Mirror editor tap
sends `text` with its frame, a re-tap sends it again, a toolbar tap or a focus event alone sends
nothing, a tap on no editor sends `none` once, a secure field sends `secure`, and a window share sends
the focused editor without a tap.

**Compiles:** `Sources/SillHost/ScopedFocusSample.swift` with the wire types listed in `module.txt`,
as one module, and this folder's `main.swift`.
