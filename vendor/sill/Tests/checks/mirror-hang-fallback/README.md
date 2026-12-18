# `mirror-hang-fallback`

**Checks:** an independent Mirror's hardware encoder hang reaches the coordinator's `encoderHung`, so it turns on the same software-encoder fallback the rest of the host uses (the `!enc.software, !useSoftwareEncoder, enc.serial > returnSerial` guard and `enterSoftwareFallback(afterHang: true)`). The mirror still ends with its note (`lost()`), and a software-encoder hang still ends only that mirror because the shared guard skips it. The wiring is read as text from `IndependentMirrorCapture.init` and `StreamCoordinator.independentPipeline`.

**Compiles:** nothing: `check.py` (Python) reads `Sources/SillHost/IndependentMirrorCapture.swift` and `Sources/SillHost/StreamCoordinator.swift`.
