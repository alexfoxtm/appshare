# `scoped-audio`

**Checks:** AppShare's one-window share sends the approved app's sound (kind 43) only to the grant's
recipient, only while that grant includes the app's sound and the recipient listens (kind 204) under
that very grant. Listening never carries over to a new grant, a revoke, or Stop. A new listen gets a new
serial, so the server sends the format again. A hello without `scopedAudio` 1 and AAC-ELD stays silent.
The pipeline key treats another process, display, grant or arm as another source, never another name.
The format fields carry their own wire names and a listen without its subscription does not decode;
The new fields round-trip, and an old `{}` format still decodes. A primary Mirror's microphone and
sound approvals belong to one live Mirror capture and their Mac-approved arms, never an ordinary
grant or an unapproved arm; approved sound still waits for the recipient to listen, and ending it
ends without ending the picture. A Full Mirror Stop revokes and clears the microphone before
dismissing its prompt, fences the input scope, and restores the display only on defer. Synthetic
identities only, no real sound.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/scoped-audio/mutants/`, never the file itself) and requires
this check to fail on every one. Coordinator mutants run the compiled check against one changed copy
of `Sources/SillHost/StreamCoordinator.swift` in the mutant's folder.

**Compiles:** `ScopedPublication.swift`, `AudioSourceRule.swift`, `StreamMessage.swift`,
`Audio.swift`, `Switcher.swift`, `ScopedDivider.swift` and `Compatibility.swift` as one module with
`main.swift` (`module.txt`, `module.py`). Reads `Sources/SillHost/StreamCoordinator.swift` for the
Full Stop order. Opens no audio device.
