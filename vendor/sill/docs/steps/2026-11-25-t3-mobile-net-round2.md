# Mobile network qualification, round 2

Branch `t3/mobile-net-round2` starts at `0646a7e15bc45a098867f71f22809ed26d9dcc5f`.

## Round 2

- The ordinary up-step retains its 360 ms age gate. At a measured RTT floor of
  360 ms or more, eight eligible clean seconds arm a 450 ms pulse at the next
  rung plus 25%, capped at the viewer's ceiling. Capture keeps its current cadence
  and scale. The host applies bitrate-only targets as they arrive. A pulse waits
  for an in-flight keyframe or a soon-due periodic keyframe, and ends early if a
  keyframe arrives. While it runs, the flight limit is the pulse rate over the RTT
  floor plus 150 ms, with a 64 KiB minimum. Catalog pacing uses the stable rate.
- The encoder returns to the stable rate as the host awaits ACKs through the end
  of the pulse. The least frame delay over the last 150 ms of pulse frames is
  compared with the median of quarter-second minimums over the preceding 2 s.
  Up to 50 ms of growth and an offered rate of at least 90% of the next rung
  allow promotion. Growth over 120 ms aborts early. A held pulse frame or a
  missing ACK by the pulse end plus the RTT floor and 500 ms also rejects
  the step. A pulse with under 200 ms of evidence, an interruption, or
  insufficient VBR output leaves the trial inconclusive. Congestion doubles the
  clean wait up to 60 s. Every verdict clears throughput and congestion
  estimates and holds ordinary downsteps for 2.5 s. A live collapse can still
  step down during that interval.
- The first away window list starts a measured picker grace for kinds 3, 4 and
  5. A first-keyframe send releases those assets. Legacy idle drains use 64 KiB
  batches, with an indivisible oversized message sent alone. Once capture
  starts, pending assets wait for video or the three-second fallback.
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

The pre-integration qualification, paired reruns, and follow-up receipts are in
`~/orca/tmp/appshare-mobile-net/net2.dfvk72/net2-results.md`.

## Follow-up

The initial picker grace now uses the credit handshake or the minimum valid RTT
reported by a legacy viewer. The measured grace rises from 350 ms at LAN speed
to 1.3 s at 130 ms RTT and to 4.5 s at 200 ms. An idle viewer without an RTT
still uses 4.5 s. The stopped fixture clears the capture format as the coordinator
does. Legacy batches recheck the lock per item and use monotonic time.

The pictureless-pick fallback also fires when the idle release has already moved
work to the bulk queue. Credit and legacy fixtures completed at about three
seconds after the pick. Both stalled on the previous tip. The dedicated legacy
batch check saw 60,140 bytes ahead of the key. The bad-profile late picks
require zero. The 5G-ok cases check pick-to-key and report pre-key catalog bytes.

In paired replays the idle credit catalog arrived in 1.43–1.47 s on 5G-ok and
about 1.01 s on LAN. The two primary late-pick timing misses cleared on rerun.
All bad-profile late picks had zero pre-key catalog bytes. The 5G-poor cases
record where the timing lands between the fast and bad profiles.

Android preserves the LAN retry attempt while resolving a saved pairing through
the deferred network. A failed account start or missed peer lookup lets a still
wanted LAN retry continue. Resume restores the LAN retry intent and the goodbye
path retains its specific reason while waiting to reconnect.

The acknowledged pulse trial was integrated in `a5d4ea0f`, `8c6a6fe3`, and
`1b801214`.

## Integrated verification

Code tip `1b801214808347307a1535899b327cc6d6af8bf6` and base `0646a7e1` ran in
paired loopback replays with seeds 1 and 2. The pure suite passed 108 groups.
Link-judge passed 129 checks and caught 40 mutants. Encoder slow-state passed
1,211 checks and caught 33 mutants. Credit-check passed 25 cases. Android
passed 160 protocol tests and 43 app tests and assembled Debug. macOS Release
and unsigned generic iOS device Release built.

- **560 ms pulse gates passed.** At 2 Mbit/s the failed-trial peaks were 553 and
  554 ms. The encoder returned to the stable rung within 0.466 s and held it
  after each failed trial. Median frame age rose by 13.82 and 13.67 ms. At
  5 Mbit/s both seeds committed 1.25 Mbit/s before 20 s, at 19.583 and
  19.473 s.
- **Matrix.** The 1 s retry recovered in 7.53–7.63 s. After the 15 s freeze,
  new keys arrived in 427–469 ms with maximum frame ages of 360–410 ms.
  The 3 s retry exceeded 9.5 s on both candidate seeds. Paired reruns reached
  9.638 and 9.692 s on the candidate and 9.592 and 9.690 s on base. The
  earlier thin-link p95 references missed once each and cleared on rerun.
- **Collapse, stalls and audio passed.** The 20 → 2 Mbit/s collapse downshifted
  in 1.157 and 1.161 s. All six short stalls held 15 Mbit/s through immediate
  recovery. Neither arm dropped audio while a keyframe was outstanding.
- **Catalog.** No-pick credit delivery took 1.402–1.481 s on 5G-ok and about
  1.01 s on LAN. All fast late picks met the +50 ms limit. All bad late
  picks had zero pre-key catalog bytes. One bad +3 s credit pick remained
  slower in the paired repeat, 3.077 → 3.334 s. The legacy timing miss
  cleared. Idle-pick, volume and pictureless-start regression checks passed.

The 3 s retry and bad +3 s credit timing gates remain open. The per-seed
Round 2 rows, paired reruns and suite receipts are in
`~/orca/tmp/appshare-mobile-net/net2-int.SColRK/int-results.md`.
