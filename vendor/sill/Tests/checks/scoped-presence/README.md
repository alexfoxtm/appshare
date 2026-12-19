# `scoped-presence`

**Checks:** `scopedPresence`, `keepsSelectedWindow` and `windowStillChosen` across liveness, capture loss, background return, viewport refit, bounds rebind and both exact-window generations. Minimized, hidden, off-Space and unknown windows keep their identity. Recovery waits for live bounds and a fresh keyframe. Only the bound frame admits picture and input; a dropped frame never counts as sent.

For a frozen choice, a move ends the choice immediately, but the device keeps its connection so it can choose again beside the note; a pending resume that comes back moved retires it the same way, and a moved live window reads waiting, never ended, so no queued picture cancels the device. A confirmed close fences picture and input but leaves the socket for the coordinator to send `windowClosed` after revoking the grant. A waiting window still gets its granted list, and a dedicated link delivers the wait kind beside it (`DedicatedLinkPolicy`). A kept off-screen window's wait is named once (minimized, another Space or a hidden app) and its return is reported once, from the watch or the capture loss, never twice. The check binds the model to the host's presence, watch, send, input and teardown paths.

**Compiles:** `Sources/SillHost/CatalogWindows.swift`, `Sources/SillHost/DedicatedLinkPolicy.swift`

`run.sh --mutants` changes one source-bound decision at a time, including reporting a moved window as closed, and requires the check to fail for each.
