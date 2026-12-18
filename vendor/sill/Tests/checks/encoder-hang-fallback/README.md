# `encoder-hang-fallback`

**Checks:** `StreamCoordinator.encoderHung`, read as text: a hardware hang enters the software fallback exactly once, under the same guard as the launch probe and the rest of the hang path (`!enc.software`, not already on software, newer than the last return to the hardware), and before a single-window share or a Full Screen Mirror resets its session. Both early returns still reset their viewer mode (the Mirror republishes its pickers too) and return, so a software encoder's own hang still ends the session as before.

**Compiles:** its own `main.swift` alone. `Sources/SillHost/StreamCoordinator.swift` is read as text, never compiled or started: the host needs ScreenCaptureKit and a device.

**Run:** From `vendor/sill`, run `Tests/checks/encoder-hang-fallback/run.sh`, or
`Tests/checks/encoder-hang-fallback/run.sh --mutants` (10 one-behavior mutants, each must fail it).
