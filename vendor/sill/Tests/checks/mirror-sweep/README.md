# `mirror-sweep`

**Checks:** the once-a-second Mirror pressure sweep: that StreamServer schedules its sweep timer every second, samples each admitted Mirror viewer once per sweep (after the credit second closes and before its counters reset), reports each admitted sample once and hands each arriving ACK to the sampler, keeps the sampler when a sweep cannot admit the picture (a lock, foreground or publication flicker must not discard an ACK), and resets it only for a new picture generation or stream; that StreamCoordinator takes and forwards each reading once, hands each reading to the Auto policy once, stores the updated policy back and applies the caps only when they change; and, with the real `ViewerCredit`, `MirrorPressure` and `AutoStreamPolicy`, a per-second run where two bad seconds do not fall yet, three bad seconds fall to 24 fps and 1280, 27 healthy seconds still wait, and 28 healthy seconds after the fall raise the rate back to 30 while the edge still waits.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/mirror-sweep/mutants/`, never the file itself) and requires
this check to fail on every one. They cover the sweep timer and sample order, the report, ACK and
sampler lifetime wiring, the admission gate, the coordinator's policy handoff and caps application,
and the real per-second policy path (an early or late fall, an early or late raise, the settle
window, the rate ladder, the long edge and caps-change reporting).

**Compiles:** `Sources/SillHost/FramePacing.swift`, `Sources/SillHost/MirrorPressure.swift` and `Sources/SillHost/AutoStreamPolicy.swift` as one module with `main.swift` (`module.txt`, `module.py`); reads `Sources/SillHost/StreamServer.swift` and `Sources/SillHost/StreamCoordinator.swift` as text.

The server itself needs Network.framework and the whole host, so a pure check cannot instantiate it: the cadence wiring is asserted on its text, and the per-second path is run with the host's real types.
