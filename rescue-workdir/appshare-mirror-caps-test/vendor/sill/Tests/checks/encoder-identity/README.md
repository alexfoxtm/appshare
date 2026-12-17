# `encoder-identity`

**Checks:** `EncoderIdentity`, the measured VideoToolbox identity (never the requested specification): an unread property is unknown and never called software; a measured software session is software and is not counted as hardware even when a session was created; unknown keeps the session's own answer; a hardware identity takes a size only when a session exists; and the raw VideoToolbox read is accepted only as a successful read of a CFBoolean - an arbitrary `NSNumber` is unknown, and so is a failed read even when the output value was filled in.

**Compiles:** `Sources/SillHost/EncoderIdentity.swift` (also symlinked into `CaptureProbe`). VideoToolbox itself remains an integration check.
