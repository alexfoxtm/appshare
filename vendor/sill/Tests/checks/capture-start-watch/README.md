# `capture-start-watch`

**Checks:** `CaptureStartWatch`, the one bound of a capture start, from the call to the first
complete frame, with a fake clock. A start that ScreenCaptureKit answers in time is still not a
picture until a frame arrives; a frame exactly at the limit is late and is never shown, and a
stalled start never shows one afterwards; a first frame in time ends the watch, so a static screen
that sends nothing more is not a stall (protected content, a locked Mac, sleep and a missing
permission keep their present answers, none of which this rule turns into a timeout). A clock that
went back is not elapsed time, and an answer after the frame changes nothing.

**Also checks, as text:** the wiring around the rule. In `WindowCapture`: the start's bound is made
after the predecessor's stop (never spent by it), a stalled start's stop runs detached so the answer
is not held behind it, a lost stream is judged by this start's own kind, and the predecessor's stop
by the predecessor's. In `StreamCoordinator`: a capture start failure goes into its own menu field
and a good start clears it, the window path gives the restart words only to a start that never
answered (one that answered without a picture points at the window), and the second viewer's Mirror
records a stall and names it. No ScreenCaptureKit session, stream or window is started.

**Compiles:** `Sources/SillHost/CaptureStartWatch.swift` alone. No ScreenCaptureKit session, stream,
window, audio, identity or system permission prompt.

**Run:** From `vendor/sill`, run `Tests/checks/capture-start-watch/run.sh`, or
`Tests/checks/capture-start-watch/run.sh --mutants` (18 one-line mutants, each must fail it).

**Also checks:** the failure's plain words, the 8 s default limit, and a caller's own limit.
