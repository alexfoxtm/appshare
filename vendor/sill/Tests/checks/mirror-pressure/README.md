# `mirror-pressure`

**Checks:** one viewer's delivery evidence per sweep, reported as healthy, pressured or idle.
Credit health requires a newly acknowledged complete video frame for this picture and no
frames waiting to be sent. A fresh frame in flight can overlap a sweep. Expired waiting frames
enter the server's existing loss and recovery path. The checks cover advancing and stalled
keyframes, trial allowance, current congestion, still pictures, generation changes, startup
(which never reads healthy, and hides neither a stalled picture nor a late queue) and the
newest end of an ACK batch.

**Compiles:** `Sources/SillHost/FramePacing.swift` and `Sources/SillHost/MirrorPressure.swift`
with `main.swift`. Legacy viewers use successful video socket completions and their own
backlog. The fixture does not start a server or exercise Coordinator policy.
