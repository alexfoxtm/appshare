# `upstep-sweep`

**Checks:** The long-RTT up-step sweep's parser and gates on a trimmed 2 Mbit/s, 560 ms loopback trace: failed-trial peak age, stale drops, recovery keyframes, a downstep below the stable rung, and median age. A trace that never starts a trial passes the peak gate. The live harness sweep stays opt-in.

**Compiles:** nothing. `run.sh` runs `Scripts/pacing/upstep-sweep.py --self-test`.
