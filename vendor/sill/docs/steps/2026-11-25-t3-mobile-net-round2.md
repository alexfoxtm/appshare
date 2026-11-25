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

The initial picker grace uses the credit handshake or the minimum valid RTT
reported by a legacy viewer. After the B1 follow-up it is 350 ms through 35 ms
RTT, 1.5 s immediately above that through roughly 134 ms, and rises to 4.5 s
at 200 ms. An idle viewer without an RTT uses 4.5 s. The stopped fixture clears
the capture format as the coordinator does. Legacy batches recheck the lock
per item and use monotonic time.

On fast away links below roughly 134 ms RTT, picks after the grace may receive
catalog bytes ahead of the key. Their performance gate is pick-to-key within
50 ms of the paired base. Picks during the grace and the measured bad-profile
late picks still require zero catalog bytes ahead of the first key.

The pictureless-pick fallback also fires when the idle release has already moved
work to the bulk queue. Credit and legacy fixtures completed at about three
seconds after the pick. Both stalled on the previous tip. The dedicated legacy
batch check saw 60,140 bytes ahead of the key. The bad-profile late picks
require zero. The 5G-ok cases check pick-to-key and report pre-key catalog bytes.

Before the B1 grace floor, the idle credit catalog arrived in 1.43–1.47 s on 5G-ok and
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

## B1 picker-grace verification

The 80 ms RTT, 2 Mbit/s fixture tested picks at +1.0 s and +1.2 s with both
credit and legacy viewers. All eight paired rows had zero pre-key catalog
bytes and met the +50 ms timing gate. The previous host put catalog bytes
ahead of the key in three of four focused credit-check cases.

5G-ok idle delivery passed at 2.054–2.055 s, and idle LAN delivery was about
1.01 s. Bad late picks, idle picks and both volume fixture startups kept
zero pre-key catalog bytes. The fast +2 s credit pick on seed 1 exceeded
the +50 ms timing gate in the primary pair and its rerun. The candidate
catalog was complete about 36 ms before both picks. A separate trace pair
measured 427.0 → 426.8 ms with no catalog bytes crossing after the pick.

The grace curve passed eight boundary and ramp checks. Credit-check
uses an RTT and key-serialization deadline and an explicit pre-key byte
allowance for fast late picks. All 29 credit cases and 108 pure check groups
passed. macOS Release and unsigned iPad Release built.

The B1 results and regression receipts are in
`~/orca/tmp/appshare-mobile-net/net2-int.SColRK/b1/b1-results.md`.

### Fast +2 s credit pick

Both builds already cap idle non-LAN catalog bulk at one-third of the credit
budget. With credit confirmed and no earlier video owed, the first keyframe
uses its indivisible allowance. In two matched seed 1 traces, base was still
delivering catalog to the viewer and owed 61,940 B and 8,014 B at the pick.
The candidate had just completed delivery and owed zero catalog bytes when
the pick arrived. In both pairs the hosts handed off the key without waiting
for another ACK.

The slower matched trace measured 358.9 → 424.0 ms. Host key handoff moved
by 5.1 ms and modeled tail repair wait rose by 61.6 ms. Another trace
showed a 100 ms uplink repair hold even though both catalogs had finished.
At fixed jitter and serialization, the relay can add up to 100 ms of
ordered repair wait per direction on this profile. Across the 24 traces,
encode to host send took at most 0.24 ms.

The +50 ms timing gate still has sampled misses. This pass leaves the
catalog and credit policy in place. The 12 paired traces and their credit
snapshots are in
`~/orca/tmp/appshare-mobile-net/net2-int.SColRK/fastpick/fastpick-results.md`.
