# `phone-mic-indicator`

**Checks:** The phone microphone's menu-bar item follows the host's decisions, and Stop runs the
host's existing stop once. The arbiter keeps one source: a second phone replaces the first (which is
told so and whose sound is never mixed in), a disarm clears it with nothing sent back, and Stop
names the source once. `MirrorAudioState` round-trips the replaced notice: mic off plus
`micNotice: "replaced"` encodes and decodes, a nil notice omits the key, and the version stays 1.
The production source is read as text: a successful arm shows the item and a disarm, a leaving
session, a failed route, a system stop and the Mac's Stop hide it; the item is named by
`PairedDevice.displayName` on the session fingerprint (never a cable id, serial, account or
fingerprint as the name); a second arm publishes the previous session's mirror audio as mic off
with the replaced notice before the new arm goes on, and the new session carries no notice; the
menu's Stop is wired to `phoneMicrophoneStop` once and the indicator never sends a second
`microphone.stopped`; and needs-trust asks the microphone trust prompt, whose own check covers it.
The status item and the live guards are not executed here.

**Compiles:** `PhoneMicrophoneIndicator.swift` (the arbiter and indicator types; the item is never
created) with the `MirrorAudioState` declaration lifted unchanged out of `Switcher.swift` (which is
only parsed), and reads `StreamCoordinator.swift` as text.
