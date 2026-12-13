# Mobile network qualification, round 2

Branch `t3/mobile-net-round2` starts at `0646a7e15bc45a098867f71f22809ed26d9dcc5f`.

## Item A. Long-RTT bitrate trials

The source described here is `ca5a9d37`. The acknowledged pulse landed in
`a5d4ea0f`, `8c6a6fe3`, and `1b801214`. The first review fixes landed in
`9d0b4116` and `878d8541`. The jitter fix and its checks landed in
`8485d970`, `473f2d3e`, and `ca5a9d37`.

- Below a 360 ms RTT floor, an ordinary up-step requires queued video younger
  than 360 ms. From 360 through 575 ms, eight eligible clean seconds initially
  arm an acknowledged trial. In this band the clean age limit is the RTT floor
  plus 100 ms. Above 575 ms, the sampler keeps counting clean seconds and
  leaves the rung unchanged. `ViewerCredit.budget` caps feedback delay at
  0.6 s, so the ordinary credit window can starve a committed rung above the
  band. An already armed trial can still start from its stored floor on an
  ACK after the current floor rises. The review records this edge.
- The encoder holds cadence and scale during a pulse and applies its bitrate
  target as it arrives. The target is
  `min(next × 1.4, known × (1 + 0.25 / 0.45))` for up to 450 ms,
  including at the viewer's ceiling. `known` is the maximum of the stable
  bitrate, 80% of the minimum among the last two keyframe delivery samples
  still within 12 s, and the last calculated trial rate within 20 s. A
  single fresh keyframe sample is enough for the estimate. The delivery
  estimate divides bits by send-to-ACK time minus the RTT floor, with a
  30 ms minimum divisor.
- A keyframe ends the pulse. So does an offered frame if admitting one more
  frame of that size would exceed the excess budget of 250 ms at the known
  rate. While the pulse runs, the video flight limit in bytes is
  `max(64 KiB, pulse × (RTT floor + 150 ms) / 8)`. Catalog pacing uses the
  stable bitrate. The trial and its 2.5 s drain cooldown allow 250 ms
  extra age in the periodic sampler, viewer-credit ACK handling, and
  frame pacing.
- An in-flight keyframe blocks a trial. The periodic keyframe guard also
  blocks when the last keyframe is more than 3.3 s and less than 4.5 s old.
  `AwayVideoQuality.keyframeIntervalFrames(fps:)` gives `HEVCEncoder` a
  four-second interval at the configured cadence.
- The encoder returns to the stable bitrate while the host awaits ACKs
  through the end of the pulse. The host takes the least delay across
  the last 150 ms of acknowledged pulse-frame encode stamps. It compares
  that delay with the lower median of quarter-second minima in the prior
  2 s. Positive delay growth reduces the carried-rate estimate from the
  measured encoder offer. For acceptance, the host adds the pre-pulse
  delay spread to that growth and requires the resulting lower rate to
  reach 1.05 × the next rung. If only the unadjusted rate clears that bar,
  the verdict is inconclusive and the host re-arms once. Two consecutive
  such verdicts cannot trigger two immediate repeats. Congestion below
  0.9 × the offer, a raised verdict at 1.1 × the known rate, and the
  remembered rate all use the unadjusted reading.
- Growth over 120 ms, a pulse frame blocked on credit, or an ACK overdue
  by the RTT floor plus 500 ms after pulse end marks congestion. Less
  than 200 ms of evidence, insufficient delay samples, or an interruption
  can leave the trial inconclusive. `systemUptime` drives the pulse
  deadline and cooldown. A wall time before the trial start makes the
  trial inconclusive because frame stamps use wall time.
- Congested trials double the clean wait up to 240 s. Ordinary downsteps
  double it up to 60 s and preserve a longer wait already in effect.
  Accepting a rung preserves the wait. The cooldown holds ordinary
  downsteps and a severe live collapse can end a trial and downstep
  immediately. At Compact, the current sampler ends a collapsed trial
  but can return no target to the encoder because there is no lower
  rung. Fable recorded this as L1.

[Trial logic](../../Sources/SillHost/LinkJudge.swift) ·
[Credit budget](../../Sources/SillHost/FramePacing.swift) ·
[Host pacing](../../Sources/SillHost/StreamServer.swift) ·
[Encoder interval](../../Sources/SillHost/HEVCEncoder.swift)

## Item B. Deferred catalog and picker grace

The first away window list starts a measured picker grace for kinds 3, 4 and
5. Successful handoff of the first keyframe releases those assets. Legacy
idle drains use 64 KiB batches, with an indivisible oversized message sent
alone. Starting capture gives each deferred catalog a three-second fallback
when no picture can be queued. The deferred and ready catalog queues share
the 64 MiB ceiling. A queued keyframe retains its place on the wire.

### Picker grace and byte ordering

The initial picker grace uses the minimum RTT of confirmed viewer credit or
the minimum valid RTT reported by a legacy viewer. B1 (`8c758393`) keeps
the grace at 350 ms through 35 ms RTT. Above 35 ms it holds at 1.5 s through
roughly 134 ms, then rises to 4.5 s at 200 ms. An idle viewer without an RTT uses 4.5 s. The stopped fixture clears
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

### B1 picker-grace verification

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

#### Fast +2 s credit pick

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

The +50 ms timing gate had sampled misses in this pass. The 12 paired
traces and their credit snapshots are in
`~/orca/tmp/appshare-mobile-net/net2-int.SColRK/fastpick/fastpick-results.md`.

Grok added credit and legacy 2 Mbit/s checks in `a4b5471d`.
The added picks occur at +1.4 s on 80 ms RTT, +1.0 and +2.0 s on
150 ms RTT, and +1.0, +2.0, and +3.0 s on 200 ms RTT. They assert zero
catalog bytes before the key. The LAN no-pick check requires completion
before 5G-ok. The grace at 150 ms is about 2.2 s, so a pick at +3.0 s
falls outside the zero-byte rows. The 80 ms rows at +1.0 and +1.2 s
retain the credit fixture's pick-to-key deadline. These three 80 ms
pick times sent 60,140 to 324,756 catalog bytes ahead of the key before B1.
Receipts are in `~/orca/tmp/appshare-mobile-net/net2-grok-gates/NOTES.md`.

## Item C. Android resume and discovery

Resume-grace redial selects the fresh LAN endpoint before discovery can
clear it. A missing endpoint arms the reconnect chain before refreshing
discovery. Immediate redials retain the listed TLS budget and retry intent.
A failed foreground retry for an unlisted saved Mac can start a consented,
deferred AppShare Network. A new LAN row keeps priority, and a failed
account start or peer lookup lets a still-wanted LAN retry continue.

- **C1.** `savedRouteRetry` holds sign-in and revocation. It cancels the
  backoff, resets the attempt, clears the pending dial, and leaves the
  banner visible. Direct and no-path outcomes re-arm the backoff for
  a retry. A first tap reports status.
- **C2.** After a busy LAN dial fails, either failure path can consume
  the latest running network snapshot. A still-wanted LAN retry can
  resume after a 10 s network-start deadline.
- **C3.** `planLanResume` stops on auto-hold, a user end, removal, or
  required pairing. An eligible resume restores its retry attempt and
  clears the user-ended flag. The goodbye path keeps its reason while
  waiting to reconnect.

The three changes and their unit tests landed in `76eaf073`.
[Retry policy](../../../sill-android/app/src/main/kotlin/sill/android/DiscoveryRetry.kt)

### Discovery follow-up

- Ending a session resets browse backoff before rescheduling and keeps a
  live browse running. `DiscoveryLoop` now has fake-NSD JVM tests for
  pause, resume, callbacks from a retired browse generation, and stop.
  The stale-row expiry is cancelled once the last stale row resolves or
  disappears. `MainActivity.onDestroy` closes discovery.
- The `viewerCredit` comment now describes paired viewers and
  negotiation through `Hello.viewerCredit`. The wire value remains 208.
  The discovery work and comment landed in `4b0ffec3`, `d4eca280`,
  `d9dfff13`, `dc83b08b`, and `0444a7b9`.
- **M1.** `9a0e9499` runs API 34+ service-info callbacks inline with
  `Executor { it.run() }`. Callbacks post state work to the main thread,
  where they check close state. Idempotent `close()` closes the loop.
  An unregister callback can reach the executor after close without a
  stopped pool rejecting it.
- **L2.** `e70c7512` consumes a pending failure only for the same saved
  Mac ID. Both failure paths pass their own Mac ID.

### Pending network dial

`7dcb9b31` and `c5d062dd` close N1 to N3, N5, F1, and F4.

- **N1 and F4.** Outside sign-in, a pending dial gets 10 s to start
  AppShare Network. A still-wanted LAN retry with an active attempt
  can return to LAN backoff. Other stuck entries expire, including an
  unwanted retry with an attempt still counted. Expiry shows
  "Couldn't start AppShare Network. Tap again."
- **N2 and F4.** An explicit paired tap or non-retry session start clears
  the pending entry. A retry with its attempt reset to zero can expire.
  Tests cover the paired-tap and session-start decisions.
- **N3 and N5.** The start time and the scheduled callback use
  `uptimeMillis`. The deadline callback explicitly marks the deadline
  reached. The stale discovery shutdown comment and test name were updated.
- **F1 and F4.** While a pending dial waits for sign-in, account
  snapshots and the deadline callback restart its 10 s clock. The
  banner says "Sign in to AppShare Network." or "Approve this phone in
  Tailscale, then return here." A following `starting` state can use
  the renewed window. An unfinished or cancelled sign-in clears the
  pending entry and shows "Sign-in wasn't finished. Try again."

The final merge suite passed 160 protocol tests and 64 app tests and
assembled Debug. The earlier discovery-only run took the app suite from
46 to 57 tests through M1 and L2. N1 to N3 and N5 brought the count
to 61 before F1 and F4. The discovery receipts are in
`~/orca/tmp/appshare-mobile-net/net2-grok-discovery/results.md` and the
later results are in `~/orca/tmp/appshare-mobile-net/results.md`.
The late-callback JVM test exercises a fake executor. API 34+ Back
with a listed Mac remains a device check.
[NSD adapter](../../../sill-android/app/src/main/kotlin/sill/android/Discovery.kt) ·
[Discovery loop](../../../sill-android/app/src/main/kotlin/sill/android/DiscoveryLoop.kt)

## Item D. Sill #71 encoder relapse guard

`1cd5fb5e` ports Sill #71 at `e1a34dcbdf5a1e66411020b47ca73d971b867533`.
After two consecutive replacement sessions go slow less than 30 s
after taking over, the stream retains the current session and stops
replacing it. The port includes slow-state checks and mutants.
[Upstream record](../../../../UPSTREAMS.md) ·
[Relapse guard](../../Sources/SillHost/EncoderSlowState.swift)

## Signed iPad rebuild

[`scripts/build-ipad-signed.sh`](../../../../scripts/build-ipad-signed.sh)
builds a signed generic iOS Release for `dev.appshare.ipad`.
`--fresh-profile` parks cached profiles with the exact team and bundle
identifier, checks the Apple Development signature and embedded
profile, then deletes the parked profiles on success. A failed build
restores them. When profiles are parked, the script prints the backup
directory and a restore command for an uncatchable termination.
`--dry-run` lists the matches and build command. The script leaves
installation to a separate step and verifies the device identifier
when `APPSHARE_IPAD_UDID` is set. The implementation and documentation
landed in `1d94b137` and `93c55b9d`.

Grok's shell checks and dry run passed. Xcode reported no available
account and no profile on the live renewal attempt. The trap restored
the parked profile byte for byte. A fresh Personal Team profile still
requires an active account in Xcode. The cached profile recorded in
that run had an expiration of 2026-11-28 at 23:30 EST. The unsigned final build
below verifies the compile and link only.
The signing receipts are in `~/orca/tmp/appshare-mobile-net/net2-grok-ipad/`.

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

### Initial integrated verification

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

At this revision the 3 s retry and bad +3 s credit timing gates remained
open. The per-seed rows, paired reruns and suite receipts are in
`~/orca/tmp/appshare-mobile-net/net2-int.SColRK/int-results.md`.

### Verification before the jitter fix

Candidate `878d8541` against `0646a7e1` completed 80 paired loopback
rows plus eight B1 early-pick pairs. One hundred eight of 109 Swift
groups passed. `iterm-input` exited 133 at the fixture's delivery
precondition. `IsSecureEventInputEnabled()` returned true, and the locked
console attributed secure input to `loginwindow`. Gradle stopped after
the build, and the final process check found no verification processes.

| Check | Result at `878d8541` |
| --- | --- |
| Link-judge | 199 checks passed, 58 of 58 mutants caught |
| Encoder slow-state | 1,211 checks passed, 33 of 33 mutants caught |
| Pacing credit and sweep self-test | All 38 credit fixtures passed. Sweep self-test passed. |
| Android | 160 protocol and 46 app tests passed. Debug APK assembled. |
| Apple | macOS Release and unsigned generic iOS Release built. |

The two 20-to-2 Mbit/s collapses stepped down within 1.16 s. All six
1.3 s stalls held 15 Mbit/s through the immediate recovery window.
All four audio rows had zero drops while a key was outstanding.
Both 1 s retries and both frozen-viewer rows passed.

The candidate's two primary 3 s retries took 9.667 and 9.592 s against
9.5 s. The base took 9.637 and 9.638 s. The paired mean across four
seeds was −2.61 ms. Seed 1 still missed on repeat and seed 2 cleared.
The bad-link 620 ms p95 reference missed both primary seeds. Seed 2
cleared on repeat, and seeds 3 and 4 passed. The four-seed paired mean
was −0.62 ms. The mobile targets passed on that profile.

All eight early B1 pairs had zero pre-key bytes and met the paired
+50 ms target. Candidate idle credit catalogs completed in 1.996 and
2.028 s on 5G-ok and 1.008 and 1.003 s on LAN. Bad-link +3 s picks
had zero pre-key catalog bytes. Seed 1 remained slower on repeat by
303.9 ms with credit and 163.9 ms with legacy. Across eight seeds the
candidate was faster on six credit pairs and seven legacy pairs.
The mean changes of −118.61 and −308.67 ms support replay timing
variation across the modeled loss and scheduling draws.

The matrix, per-seed distributions, build logs, and process
check are in `~/orca/tmp/appshare-mobile-net/net2-final/final-results.md`.

### Item A measurements and gate restatements

The saved `878d8541` tables used the fixed +15 ms median limit.
The final sweep uses `max(15, 30 / link Mbit/s)` ms above base. It
retains the 15 ms allowance at 2 Mbit/s and above. At 1.7 Mbit/s,
larger delta frames add an estimated 16.75 ms of serialization.
The measured median increase is about 16.2 to 16.4 ms, with
16.28 to 16.40 ms in the steady-rung samples alone. At 1.625 Mbit/s
the figures are 17.53 ms estimated and 17.2 to 17.4 ms measured. Both ranges fit the link-scaled allowance. The 1.7 Mbit/s
whole-run medians exceeded the old limit on all four seeds and
their repeats. The same increase appeared in Opus's pre-fix
`5acfa9d3` comparisons. The failed-trial peaks and step-backs passed
on all four final 1.7 Mbit/s seeds.

At 2 Mbit/s and 560 ms, one primary seed recorded no failed trial.
Two fresh seed 2 repeats exercised rollback and passed with peaks
of 482.17 and 489.89 ms. Seeds 3 and 4 also exercised rollback and
passed. Both 2 Mbit/s jitter seeds passed. At 5 Mbit/s with no jitter,
the candidate reached 1.25 Mbit/s at 19.479 and 19.480 s.

The 5 Mbit/s climb target is phase-dependent with ±60 ms of jitter.
Fable accepted the earlier seed 2 measurement of 20.34 s as a
climb-timing deviation. The `878d8541` measurements found larger misses against 20 s. Times below are seconds from connection.

| Seed | Primary climb | Paired repeats |
| --- | ---: | --- |
| 1 | 27.671 | 19.565, 18.357, 20.437 |
| 2 | 19.531 | 19.554 |
| 3 | 19.475 | |
| 4 | 28.392 | 27.554 |

The seed 1 repeat that climbed at 19.565 s also committed to 5 Mbit/s
at 43.29 s and held that rung through the last frame. Overall median
age rose from 288.40 to 478.13 ms, with a 515.08 ms median during the
steady part of that rung. The other eight pairs kept lower rungs
after probing and stayed inside the recorded +15 ms median allowance.
The slow climb and the intermittent high-rung promotion are distinct
observations in the jitter fixture.

At 700 and 800 ms the 2 Mbit/s rows stayed on base behaviour, consistent
with the 575 ms arming limit. At about 0.65 Mbit/s and below, the
synthetic encoder's 50 KB keyframes keep both sides from accumulating
clean seconds for a trial. The 0.3 and 0.4 Mbit/s rows therefore leave
Fable's Compact A1 case with unit evidence only. The 575 ms boundary
also has unit coverage. Real VideoToolbox output still needs to show
that it can provide enough evidence inside a 450 ms pulse.

The earlier opt-in sweep covered 11 rows. Its saved CLI verdict was 10 of 11
on seed 1 and 9 of 11 on seed 2. Both 1.625 Mbit/s rows and their
repeats exceeded the recorded +15 ms median allowance. The 1 Mbit/s
seed 2 failed-trial peak of 683.1 ms exceeded 662.8 ms. Its same-seed
repeat and seeds 1, 3, and 4 committed a trial without rollback and
passed the remaining checks. Treat that peak as an isolated timing
observation.

### Jitter false promotion at the final tip

In the pre-fix 5 Mbit/s jitter case, a bounded pulse measured enough
capacity to re-arm. The next pulse offered 7 Mbit/s. The growth
estimator took the least delay from a 150 ms window. An unusually low
jitter sample hid part of a measured 60 to 110 ms queue increase.
With ±60 ms RTT jitter, the growth reading can be off by about 30 ms
and the resulting rate can vary by roughly 5 to 10%, enough to clear
the 5% acceptance margin.

`8485d970` measures the pre-pulse spread over the preceding two
seconds. The spread is the nonnegative difference between the median
of all acknowledged delays and the baseline median of quarter-second
minima. The acceptance estimate uses
`offer × before / (before + max(0, growth) + spread)`, where
`before` is the elapsed offer time through the selected sample.
When only the unadjusted estimate clears 1.05 × the next rung, the
trial is inconclusive and can repeat once without another clean wait.
The spread applies to acceptance. Congestion, raised trials, and the
remembered rate keep the unadjusted reading.

On the expanded link-judge suite at `e70c7512`, the new checks
reported 9 failures and 202 passes. After the fix all 211 passed.
At ±60 ms, 1,000 simulations at each of 1.25, 2.5, and 5 Mbit/s
had 5, 10, and 17 promotions to a rung at the link rate before the
fix and zero at each rate after it. Opus caught all 64 link-judge
mutants, including the retargeted LJ48. Encoder slow-state passed
1,211 checks and caught all 33 mutants.

The Swift sources at `ca5a9d37` match Opus's measured `b5c1f26e`.
All rows below are paired loopback comparisons against `0646a7e1`
at 560 ms RTT.

| Profile | Paired runs | Median age increase | Failed-trial peak range | 1.25 Mbit/s climb |
| --- | ---: | ---: | ---: | ---: |
| 2 Mbit/s, steady | 2 | +13.21 to +13.22 ms | 481.98 to 488.78 ms | 19.714 s on both |
| 5 Mbit/s, steady | 2 | +13.75 to +14.22 ms | 453.25 to 471.16 ms | 19.457 to 19.556 s |
| 2 Mbit/s, ±60 ms | 2 | +9.49 to +11.55 ms | 504.33 to 564.89 ms | 19.652 to 23.751 s |
| 5 Mbit/s, ±60 ms | 8 | +8.76 to +11.04 ms | 342.09 to 490.37 ms | 19.455 to 27.631 s |
| 1.7 Mbit/s, steady | 1 | +16.08 ms | 524.50 ms | 19.770 s |

All eight 5 Mbit/s jitter pairs held 2.5 Mbit/s without promoting to
the link rate. The pre-fix comparison of six pairs had one promotion
with a +189.72 ms median increase. After the fix, step-back was at
most 0.461 s on those jitter pairs, with zero below-stable downsteps.
The jitter climb median moved from 23.56 to 19.57 s. The 27 to 28 s
runs reset the eight-clean-second count under jitter. The climb time
is reported as a phase-dependent target. The 1.7 Mbit/s row exceeded
the old +15 ms limit and fits the link-scaled allowance of about
17.65 ms.

The simulator and paired measurements are in
`~/orca/tmp/appshare-mobile-net/net2-A-jitter/results.md`.
The earlier pulse measurements are in
`~/orca/tmp/appshare-mobile-net/net2-A.SXdNQi/A-fix-results.md`.

### Final sweep scorer

The sweep at `ca5a9d37` has 12 row definitions. `--score` reads
existing logs. `c90f83b9` applies the episode and whole-run rules
from Fable's part 1 review. `4677bc04` scales the median allowance.

- A trial must be inside the 360 to 575 ms shaped-delay band. A row
  at twice the stable rung or higher requires a trial if the base
  has eight consecutive one-second samples with zero withheld
  frames and zero stale drops. A sample gap over 1.6 s breaks the
  run. With too little clean base time and no candidate trial, the
  verdict is held as `skip harness-limit`.
- `net.waitKey` counts frames withheld while waiting for a keyframe.
  Consecutive nonzero samples make one episode. On a clean base,
  an episode outside a failed-trial window must start between one
  second before a committed pulse and three seconds after it ends.
  The scorer flags unattributed episodes.
- For a base with episodes and a candidate with no trial where
  none is required, the withheld-frame tripwire is base plus
  `max(15, 25% of base)`. Fewer than three tripping pairs for
  the row are held. Three or more trigger a miss.
- A rollback window spans one second before the pulse through three
  seconds after it ends. Its peak may be up to base median plus
  370 ms. It allows zero stale drops, zero withheld frames, and
  zero downsteps below that trial's stable rung. Outside failed
  windows, stale drops and downsteps may not exceed base. The
  scorer counts a raised pulse that re-arms within three seconds
  as inconclusive in the target logs.
- The whole-run median allowance is
  `base + max(15, 30 / link Mbit/s)` ms. That gives 18.46 ms at
  1.625 Mbit/s and 21.82 ms at 1.375 Mbit/s.

| Saved pairs re-scored | Pass | Miss | Held |
| --- | ---: | ---: | ---: |
| Opus jitter fix, two sweeps and five repeat directories | 24 | 5 | 5 |
| `878d8541`, primary sweeps for seeds 1 and 2 | 18 | 2 | 2 |

The 1.625 Mbit/s rows pass under the final median rule. Scoring
the same five directories as Opus's initial pooled report moves
two median misses to passes, from 21 passed, 4 missed, and 5 held
to 23 passed, 2 missed, and 5 held. The two later rerun directories
add one pass and three episode misses. The Opus misses are `compact-4x` in two of seven pairs and
`rung125-1.1x` in three of three seed 1 pairs. Seed 2 of
`rung125-1.1x` passes. Four 800 ms pairs pass as excluded band,
and one is held by the tripwire. Both historical `compact-4x`
pairs flag an episode, with the 683.1 ms peak also flagged on
seed 2. In Opus's trace analysis, that peak was the periodic
keyframe before the pulse. The pulse itself peaked at 463 ms.

The final tables are in
`~/orca/tmp/appshare-mobile-net/net2-final/final-tip-sweep.md`.
The earlier scorer comparisons are in
`~/orca/tmp/appshare-mobile-net/net2-grok-gates/NOTES.md`.

### Open qualification items

- **650 kbit/s periodic-keyframe stale episodes.** The scorer flags
  withheld-frame episodes outside trial windows in `compact-4x`
  and seed 1 of `rung125-1.1x`. Fable part 2 ruling pending in
  `results.md`.
- **Compact keyframe floor.** The synthetic encoder at
  `Scripts/pacing/main.swift:130` floors the Compact keyframe at
  50 KB, even for `compact-2x-kf8` with `--kf 8000`. The stock
  cases remain held. With the floor lowered in Opus's scratch
  build, both 0.5 Mbit/s pairs ran trials and rolled them all back
  with median increases of at most 0.4 ms. The 0.3 and 0.4 Mbit/s
  pairs still ran no trial with 8 KB keyframes.
- **Q4 standing queue.** The approximately 230 ms queue observed
  before the fix fit inside the approximately 1.2 s credit window
  at 5 Mbit/s. The current downstep rule still depends on withheld
  frames, so a queue inside the credit window can persist.
- **Near-rung climb.** Links within 1.11× of the next rung can
  climb more slowly. At 10 Mbit/s, 140 of 200 simulations reached
  9 Mbit/s by 125 s after the fix, down from 198 of 200.
- **±100 ms residual.** The simulator still promoted to the link
  rate in 4 of 1,000 seeds at 5 Mbit/s and 2 of 1,000 at
  2.5 Mbit/s. Before the fix the counts were 166 and 160.

### Final merge suites

The merge suites ran on `ca5a9d37`. All 109 Swift groups passed,
including iTerm input with Secure Event Input off. Link-judge
passed 211 checks, encoder slow-state passed 1,211, and the
sweep self-test passed. Android passed 160 protocol and 64 app
tests, assembled Debug, and stopped its Gradle daemon. macOS
Release and unsigned generic iOS Release built. The suite logs
are in `~/orca/tmp/appshare-mobile-net/net2-final/final-tip-suites.md`.
Timing results use Opus's saved pairs and the historical rescore.

## Reviews

| Review | Revision | Verdict and disposition |
| --- | --- | --- |
| Neon merged-range review | `0646a7e1` | Request changes. Three Medium findings covered foreground LAN redial, deferred network fallback, and pictureless catalog delivery. The round includes fixes for all three. |
| Neon first round 2 review | `3ed6e864` | Request changes. One High covered the first up-step design and two Medium findings covered residual catalog and Android retry paths. The acknowledged pulse and follow-up commits address those paths. The Sill #71 relapse policy retains upstream parity. |
| Fable round 2 review | `1b801214` | Request changes for Item A. A1 covered the failed-trial queue, A2 the ceiling clamp, A3 promotion evidence, and A4 collapse and clock handling. B1 and C1 to C3 followed. |
| Fable round 2 re-review | `0444a7b9` | Request changes for M1, the NSD executor shutdown, and L5, this record. No High findings. Fable accepted the link-scaled median, phase-dependent climb target, RTT band, and Compact fixture limitation. The Compact collapse, non-decaying wait, aged rate estimates, and failed-trial sweep scope remained Low findings. |
| Fable M1 and L2 check | `e70c7512` | Approve with nits. NSD executor handling and same-Mac ownership were fixed. Later commits closed the pending-entry expiry findings. |
| Fable final check, part 1 | `7dcb9b31` | Approve with nits and no High or Medium findings. F1 and F4 went into the Android follow-up, F2 and F3 into the scorer, and F5 into this record. |

Review receipts are in `~/orca/tmp/appshare-mobile-net/results.md`
under Reviews, and in `fable-review-round2.md`,
`fable-rereview-round2.md`, `fable-check-m1l2.md`, and
`fable-check-final-part1.md` in the same directory. Physical Galaxy NSD, iPad presentation and renewal, real
cellular and Tailscale relay paths, and hardware encoder acceptance
remain separate from these synthetic runs.
