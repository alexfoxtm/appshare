# iPad keyboard transition

**Compiles:** the iPad client's `StreamFit.swift` and `StreamZoom.swift` with the timeline in `main.swift`.

**Checks:** transition geometry and click readiness during docked keyboard show and hide, rapid reversals, rotation, different pane sizes, timeout, and a Mac minimum-height constraint. The pointer checks undo the same zoom as the input overlay before mapping through the video rect. The timeline prints the former and new geometry at each event. UIKit owns actual animation timing and event delivery.

Run `./run.sh` or use `./run.sh --mutants` to check that each deliberate rule break fails.
