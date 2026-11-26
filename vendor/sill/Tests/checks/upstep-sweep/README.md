# `upstep-sweep`

**Checks:** The long-RTT up-step sweep's parser and gates on a trimmed 2 Mbit/s, 560 ms loopback trace. A rolled-back trial is judged on its peak age, and on stale drops, recovery keyframes and a downstep inside that trial. When nothing rolls back, those three are counted over the whole run and compared with base (recovery allows +15; stale drops and downsteps allow +0). Below 2× the stable rung, no trial passes the peak gate. At 2× and above, inside the 360–575 ms band, no trial misses. Outside that band a trial misses, and 800 ms with no trial passes as an excluded band. One case commits a promotion and then injects a stale drop and a downstep; that case must miss. The live harness sweep stays opt-in.

**Compiles:** nothing. `run.sh` runs `Scripts/pacing/upstep-sweep.py --self-test`.
