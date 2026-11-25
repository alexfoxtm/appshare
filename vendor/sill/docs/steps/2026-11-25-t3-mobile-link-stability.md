# Mobile-link pacing and Compact startup

Branch `t3/mobile-link-stability` started at `3303fe81` on 2026-11-25.

The loopback harness uses 60 fps with 30 KB deltas and 562.5 KB keyframes for
Balanced · Retina, AppShare's default away quality for one-window sharing.
The keyframe size scales the harness's 150 KB Low keyframe by the 15/4 bitrate
ratio. Each test catalog has about 513 KB of icons. The LAN profile is unshaped.
The mobile profiles use ordered one-way jitter and per-segment loss with an RTT
repair in both directions. The relay emulates head-of-line delay and a downlink
rate limit. TCP congestion-window reductions are outside the model. The switch
kills the initial connection in both directions at 30 seconds and leaves the
listener available for a fresh dial. Background suspends the client reader and
its timers' network writes for 15 seconds.

Saffsanity/sill#432 introduced the one-second home queue age budget, withheld
recovery keyframes on backed-up connections, spaced shared recovery requests,
and a 64 MiB queue ceiling. This port retains the away byte budget and uses the
requested 10-second home and 30-second remote or background drain limits.
The one-second sweep enforces the limits even during a still picture. Evicted
connections stop receiving messages before their cancellation callback runs.

Saffsanity/sill#427 described the catalog burst and slow links below Low.
The full catalog sends the window list, settings and Mac info immediately.
Away app icons and the app list follow the first keyframe's send completion.
After three seconds with no keyframe queued, the catalog releases the assets
for viewers waiting to choose something. The scoped app picker retains its
existing request and response order.

An opted-in paired away viewer starts at Compact when the host sees RTT above
150 ms for at least 1.5 seconds before video. The probe waits at most 3.5
seconds from hello. Compact runs at 15 fps with a 250 kbit/s video target.
The existing live adaptation can lower the video target to 250 kbit/s for
opted-in away viewers. Old viewers keep the previous adaptive floor.
Both Apple and Android advertise the same optional hello field. The host
uses the existing stream format and the existing capture and input grants.
The rate is session-local and leaves saved home and away settings intact.

## Verification

- All 104 checks passed through `Tests/checks/run-all.sh` in six disjoint
  shards, including 44 frame-pacing assertions. The repo-rules rerun passed
  after the new check README was brought into its required format.
- Mac release build, iPad simulator-target build (arm64 and x86_64), and
  Android unit tests (156 protocol and 36 app) passed.
- Loopback TLS captured the window list, keyframe, icon and app list in that
  order. The base sent the icon and app list before the keyframe. An
  unpicked connection received the window list immediately and the assets
  about three seconds later.
- A connection-level probe classified opted-in RTT samples around 202 ms as
  relayed, samples around 82 ms as standard, and a peer without the opt-in
  as legacy at 201 ms.
- The twelve-run fixed-size comparison against `3303fe81` is in
  `.build/pacing/runs/20261125-093716/summary.txt`. The new harness input
  was compiled before its changes were committed as `3aa96dd0`.
  First keyframe improved from 2.38 to 1.42 seconds on 5g-poor and from
  5.49 to 3.10 seconds on bad. The switch recovered after 9.49 seconds
  instead of 10.03. Both background runs resumed after a 15.01-second gap.
- A separate 0.3 Mbit/s fixture used 30 KB keyframes and 1.5 KB deltas at
  15 fps over the bad profile's delay, jitter and loss. It got the first
  keyframe at 1.64 seconds and averaged 15.05 fps. Frame age was 528 ms
  median and 1,133 ms p95.

The fixed-size comparison measures pacing and catalog order under identical
offered load. Balanced still exceeds the poor and bad profiles. The background
fixture models a reader that goes silent and resumes, with buffered old frames
on both revisions. Compact's encoded bandwidth, quality, audio headroom and
foreground recovery still need physical-device qualification over Tailscale.

## Round 2

Paired viewers can negotiate cumulative byte credit with kind 208. Each
viewer returns bytes read even during an incomplete frame. The host accounts
for data from its own send queue through TCP, TLS, and the receiver. It budgets
twice the estimated feedback delay times the current video target or measured
goodput under sustained pressure, subject to an 8 KiB floor and a 1 MiB
ceiling. The calculation uses a 650 kbit/s minimum rate to leave room for
control, audio and catalog traffic. ACKs are spaced at 25 ms while bytes flow,
with immediate acknowledgements for the offer and keyframes. The connection's
existing ping timer flushes the remainder.

The host retains up to 150 ms of encoded video, capped at 12 frames and
1 MiB, with a single access unit allowed to exceed the byte limit. It drops
the queued reference chain as a unit. An indivisible keyframe can cross an
otherwise drained connection. The host also accounts for reliable control
messages. Catalog assets share the available credit, and audio packets may be
skipped when credit is exhausted.

An unacknowledged frame older than one second fences the old reference chain.
The host waits for it to drain and requests a new keyframe. Each negotiated
viewer measures excess frame age with the host's pong timestamps and the
viewer's monotonic clock. It acknowledges discarded data and waits for a fresh
keyframe before delivering pictures again. Home connections can use credit
and freshness without entering the away ladder.

The default away ladder is 250 kbit/s at 15 fps, 650 kbit/s at 24 fps,
1.25 and 2.5 Mbit/s at 30 fps, 5 and 9 Mbit/s at 60 fps, and the user's
configured maximum. Capture scales start at 1× and reach 1.5× at 9 Mbit/s;
the saved maximum caps every axis. The host picks a lower sustainable rung
after two congested seconds, leaving 25% headroom in the two pressure samples.
It probes one rung higher after eight clean active seconds and doubles that
wait on a downstep, up to 60 seconds. The scoped stream reopens capture with
the new encoder target and a distinct capture epoch. A settings or window
publication carries the existing grant and preserves control ownership.
Peers that omit credit keep their previous pacing and Compact behavior.

Android budgets about two seconds for a direct attempt when the exact paired
embedded node is online. It retries the saved routes in the foreground after
1, 2, 4, 8 and then 15 seconds, with 20% jitter in either direction. A
sequential direct failure opens the embedded route, and certificate and
ALPN refusals still stop the attempt. iOS adds 20% jitter to its reconnect
checks and retry deadlines while retaining the immediate first dial.

The Mac emits a public `share.stop` reason and connection disposition before
restoring the window. It distinguishes capture access, missing bounds, failed
refit or capture restart, background expiry, disconnect, revocation, lock,
user Stop and switch outcomes. A capture callback also reports a public
frame-status or stream-error code through `share.windowUnavailable`. The two
Activity Monitor incidents remain unattributed. The recorded idle counters
and restoration lines do not identify the branch that ended either share.

### Round 2 verification

Base `3303fe81` and round 1 `c0262b09` use the saved fixed-frame comparison
in `.build/pacing/runs/20261125-093716`. The saved round-1 host source checksum
matches `c0262b09`. Round 2 uses `b5a3f7cd`'s target-following harness in
`.build/pacing/qualification/runs/20261125-102151`. Later commits leave the
harness's compiled host and default reader behavior unchanged. Each fake GOP
has a byte allowance from the active bitrate and cadence. Keyframe weight
uses the capture size, and the remaining bytes go to dependent frames.

The thin-link statistics begin 10 seconds after the first keyframe. The
other samples begin five seconds after connect. Goodput is the received
application payload and framing per second, including control and catalog.
The LAN row is the unshaped loopback fixture. Each thin-link seed is shown.

| Profile | Build | First key s | FPS | Age p50 ms | Age p95 ms | RTT p50 ms | Longest gap s | Switch s | Mbit/s |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lan | Base | 0.42 | 60.03 | 0.47 | 2.21 | 0.62 | 0.06 | – | 15.50 |
| lan | Round 1 | 0.41 | 60.06 | 0.38 | 0.62 | 0.47 | 0.07 | – | 15.51 |
| lan | Round 2 | 0.42 | 60.03 | 0.33 | 0.43 | 0.35 | 0.06 | – | 15.04 |
| 5g-ok | Base | 0.68 | 60.31 | 123.47 | 277.87 | 159.86 | 0.29 | – | 15.57 |
| 5g-ok | Round 1 | 0.64 | 60.14 | 121.05 | 274.13 | 162.61 | 0.30 | – | 15.53 |
| 5g-ok | Round 2 | 1.21 | 57.06 | 106.27 | 286.43 | 147.55 | 0.51 | – | 12.22 |
| 5g-poor | Base | 2.38 | 10.26 | 3460.99 | 3914.20 | 3246.68 | 1.09 | – | 4.96 |
| 5g-poor | Round 1 | 1.42 | 11.64 | 2548.69 | 2949.28 | 2327.88 | 1.19 | – | 4.96 |
| 5g-poor | Round 2 seed 1 | 1.19 | 36.86 | 348.38 | 511.44 | 434.99 | 0.35 | – | 2.58 |
| 5g-poor | Round 2 seed 2 | 1.04 | 36.61 | 338.56 | 543.49 | 414.07 | 0.35 | – | 2.56 |
| 5g-poor | Round 2 seed 3 | 1.05 | 36.54 | 344.26 | 565.99 | 419.89 | 0.37 | – | 2.57 |
| bad | Base | 5.49 | 4.04 | 9159.46 | 10172.87 | 8322.49 | 2.63 | – | 2.00 |
| bad | Round 1 | 3.10 | 3.69 | 8667.32 | 9680.27 | 7801.55 | 2.83 | – | 1.99 |
| bad | Round 2 seed 1 | 1.83 | 14.14 | 341.27 | 587.32 | 581.25 | 0.77 | – | 0.42 |
| bad | Round 2 seed 2 | 1.40 | 20.96 | 441.52 | 599.03 | 584.99 | 0.89 | – | 0.74 |
| bad | Round 2 seed 3 | 2.28 | 16.44 | 362.74 | 569.35 | 523.18 | 0.94 | – | 0.49 |
| bg | Base | 0.66 | 41.09 | 128.28 | 13984.98 | 161.12 | 15.01 | – | 10.84 |
| bg | Round 1 | 0.61 | 39.76 | 128.25 | 14037.50 | 157.60 | 15.01 | – | 10.52 |
| bg | Round 2 | 1.22 | 27.24 | 64.97 | 258.17 | 98.03 | 15.18 | – | 4.65 |
| switch | Base | 0.66 | 52.13 | 123.57 | 307.34 | 160.15 | 10.04 | 10.03 | 13.63 |
| switch | Round 1 | 0.65 | 53.30 | 123.41 | 304.88 | 153.74 | 9.50 | 9.49 | 13.94 |
| switch | Round 2 | 1.11 | 39.85 | 104.35 | 291.33 | 112.54 | 9.70 | 9.68 | 8.57 |

The background reader froze for 15 seconds without sending Goodbye. Its first
presented picture after resuming was a keyframe in 0.12 s. The maximum
presented age after resume was 188 ms, down from 14,953 ms in the fixed
round-1 run. All three repeats on each thin link passed the age and fps gates.
The 5g-ok run reached 57 fps with 106 ms median age.

Switch took 9.68 s with the reference client's three-second retry delay,
against round 1's 9.49 s. Loss detection took 5.99 s in both runs. Ready
followed about 3.10 s later. The first frame after ready took 0.59 s
in round 2 and 0.40 s in round 1. A separate fixture using the Android
policy's one-second initial wait recovered in 7.75 s. That run still used
the synthetic reader's six-second receive-silence floor. Android's physical
embedded route uses a 16-second base floor.

A legacy receiver fixture without the capability sustained 60.1 fps at
118 ms median age on 5g-ok using fixed frames. A separate 20 → 2 Mbit/s
fixture stepped down after 1.16 s and reached 1.25 Mbit/s after 6.16 s.

Physical qualification still needs Galaxy Fold and iPad measurements of
direct and relayed Tailscale paths, encoder keyframe sizes and bitrate,
audio continuity, first-picture latency, foreground freshness, switch
recovery and actual direct-to-embedded fallback. Repeat the idle Activity
Monitor share and correlate `share.stop` with the capture and connection logs.

All 104 pure checks passed in six disjoint runs of `Tests/checks/run-all.sh`.
The Mac release build passed. The unsigned Release iPad simulator-target
build passed for arm64 and x86_64. Android's offline unit tests passed
157 protocol and 36 app tests. The harness executables linked no screen or
video frameworks and used the synthetic loopback test environment.
`CLAUDE.md` remains 7,214 bytes.
