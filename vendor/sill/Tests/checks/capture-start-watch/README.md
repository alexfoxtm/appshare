# `capture-start-watch`

**Checks:** `CaptureStartWatch`, the one bound of a capture start, from the call to the first
complete frame, with a fake clock. A start that ScreenCaptureKit answers in time is still not a
picture until a frame arrives; a frame exactly at the limit is late and is never shown, and a
stalled start never shows one afterwards; a first frame in time ends the watch, so a static screen
that sends nothing more is not a stall (protected content, a locked Mac, sleep and a missing
permission keep their present answers, none of which this rule turns into a timeout). A clock that
went back is not elapsed time, and an answer after the frame changes nothing.

**Compiles:** `Sources/SillHost/CaptureStartWatch.swift` alone. No ScreenCaptureKit session, stream,
window, audio, identity or system permission prompt.

**Run:** From `vendor/sill`, run `Tests/checks/capture-start-watch/run.sh`, or
`Tests/checks/capture-start-watch/run.sh --mutants` (10 one-line mutants, each must fail it).

**Also checks:** the failure's plain words, the 8 s default limit, and a caller's own limit.
