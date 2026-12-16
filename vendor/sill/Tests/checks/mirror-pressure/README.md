# Mirror pressure

Run `./run.sh` for synthetic sweeps using the host's `MirrorPressure`, `FramePacing` and `ViewerCredit`. Run `./run.sh --mutants` to check that changes to the sampling rules fail those same checks.

Each sweep reports healthy, pressured or idle. Credit health requires a newly acknowledged complete video frame for this picture and no frames waiting to be sent. A fresh frame in flight can overlap a sweep. Expired waiting frames enter the server's existing loss and recovery path. The checks cover advancing and stalled keyframes, trial allowance, current congestion, still pictures and generation changes. Legacy viewers use successful video socket completions and their own backlog.

The fixture does not start a server or exercise Coordinator policy.
