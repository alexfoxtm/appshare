# `mic-wiring`

**Checks:** the host wiring's pure rules for the phone microphone (design v2.1): the process writing the feed is never an allowed reader, under `anyReader` or a granted app; the share and the phone's session button are two owners of one reader binding and one default-input route, so the button's `anyReader` wins while armed, a share change never overrides it, the route ends only with the last owner, and a disarm ends at the share's own binding or `.none`; a failed begin leaves no owner; and the pass-through's source is a real input UID, never AppShare Microphone's own.

**Compiles:** `Sources/SillHost/MicrophoneReaders.swift`, `HALMicrophoneOutput.swift` and their output dependencies. Opens no audio device.
