# `phone-mic-indicator`

**Checks:** The phone microphone's menu-bar item follows the host's decisions, and Stop runs the
host's existing stop once. The arbiter keeps one source: a second phone replaces the first (which is
told so and whose sound is never mixed in), a disarm clears it with nothing sent back, and Stop
names the source once. `MirrorAudioState` round-trips the replaced notice: mic off plus
`micNotice: "replaced"` encodes and decodes, a nil notice omits the key, and the version stays 1.
The production source is read as text: a successful arm shows the item and a disarm, a leaving
session, a failed route, a system stop and the Mac's Stop hide it; the item is named by
`PairedDevice.displayName` on the session fingerprint (never a cable id, serial, account or
fingerprint as the name); a takeover records the replaced notice for the previous phone with its
own picture scope, the old phone's list carries it as mic off even though the Mirror grant names
the new phone, and the arm publishes it before clearing it and before the new arm's mic goes on;
the menu's Stop is wired to `phoneMicrophoneStop` once and the indicator never sends a second
`microphone.stopped`; and needs-trust asks the microphone trust prompt, whose own check covers it.
The status item and the live guards are not executed here.

**Compiles:** `PhoneMicrophoneIndicator.swift` (the arbiter and indicator types; the item is never
created) with the `MirrorAudioState` declaration lifted unchanged out of `Switcher.swift` (which is
only parsed), and reads `StreamCoordinator.swift` and `AppModel.swift` as text.

**Mutants:** `run.sh --mutants` changes one place at a time in the arbiter, the notice and the text
read here; each change must compile and make the check fail.
