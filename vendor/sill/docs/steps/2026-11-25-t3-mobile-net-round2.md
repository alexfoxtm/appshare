# Mobile network qualification, round 2

Branch `t3/mobile-net-round2` starts at `0646a7e15bc45a098867f71f22809ed26d9dcc5f`.

## Round 2

- The ordinary up-step retains its 360 ms age gate. When the measured minimum RTT reaches
  that gate, eight eligible clean seconds allow a 1.65 s bitrate trial at the current
  cadence and capture scale. The trial includes up to 12.5% headroom within the user's
  ceiling. Excess age triggers rollback before the deadline. Sufficient acknowledged
  bitrate is required to commit the full rung. A failure doubles the next wait, up to 60 s.
- The initial away window list opens a picker grace for catalog kinds 3, 4 and 5.
  A 4.5 s grace covers list delivery, up to 3 s at the picker and a lossy return path.
  Confirmed LAN-speed links can release after 350 ms and use the idle credit window.
  A stopped source with cached format can release after 1.5 s. A real first-keyframe
  send releases the deferred catalog. A legacy viewer that
  has gone idle drains it in batches of up to 64 KiB, with an indivisible oversized
  message sent alone. Once capture starts, the remaining batches wait for video.
- Android retains the new foreground browser's resolved LAN address on an immediate
  resume-grace retry. The retry for other live drops can refresh discovery as before.
- Upstream Saffsanity/sill #71 adds a stop to the encoder replacement loop after the
  second consecutive relapse within 30 s of a successful replacement.

### Merged-range review

- Resume-grace redial selects the fresh LAN endpoint before discovery can clear it.
  A missing endpoint arms the reconnect chain before refreshing discovery and waiting
  for a route. Immediate fresh redials retain the listed TLS budget and retry intent.
- A failed foreground retry can start a consented, deferred AppShare Network if
  the saved Mac is still unlisted on LAN. A newly resolved LAN row keeps priority.
- Starting capture gives each deferred catalog a three-second fallback when no
  picture can be queued. The deferred and ready catalog queues share the 64 MiB
  ceiling. A queued keyframe retains its place on the wire.

## Qualification

Use `PACING_OUT` for both the disposable hosts and the client identity, and write the
outputs outside the worktree. Build with `Scripts/pacing/build.sh 0646a7e1`, then run
`python3 Scripts/pacing/mobile-net.py --group matrix --output <directory>` from
`vendor/sill`. The runner also defines the RTT, stalls, collapse, audio and catalog
groups. It reuses the seed on each side and starts each base/new pair together.

The loopback fixture sends synthetic video, sound and catalog data. It covers paired
Home TLS, away TLS, shaped mobile paths, stalled reads and fresh redials. Physical
radio, Galaxy NSD, iPad presentation and hardware encoder acceptance are separate.

Two-seed base/candidate runs covered the full matrix and every supplemental case.
The pure suite passed 108 groups. Credit-check passed 20 cases, including the
three-second no-picture fallback and the catalog cap. Android passed 160 protocol
and 41 app tests and assembled Debug. macOS Release and unsigned generic iOS
device Release built. The slow-state suite passed 1,211 checks and caught 33 mutants.

- At 560 ms and 5 Mbit/s the new host committed 1.25 Mbit/s at 18.94 s. At 2 Mbit/s
  the saturated probe rolled back in 0.86–0.93 s in the main pair. Both rates missed
  the base median-age gate. The saturated peak at about 1.0 s missed against a
  0.48–0.51 s base peak. Paired reruns reproduced the age misses.
- Late picks at two and three seconds had no catalog bytes ahead of the first
  keyframe for either viewer mode. Idle LAN delivery passed the two-second gate.
  Fresh idle 5G-ok delivery exceeded two seconds, and some pairs missed the
  strict pick-to-key comparison. Both volume fixture startups sent the complete
  catalog after the keyframe.
- The 1 s path retry and 15 s freeze passed. The 3 s path retry missed its
  9.5 s limit on both base and candidate. The live collapse downshift and all
  three short stalls passed. One bad audio seed had seven drops with an
  outstanding keyframe. Its paired rerun dropped one packet on each side.

The network qualification still has open gates. Per-seed tables, paired reruns,
and raw receipts are in `~/orca/tmp/appshare-mobile-net/net2.dfvk72/net2-results.md`.
