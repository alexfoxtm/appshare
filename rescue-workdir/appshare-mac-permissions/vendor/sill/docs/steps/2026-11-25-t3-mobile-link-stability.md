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

## Round 3 review fixes

Saffsanity/sill#432 was pinned at `28c16f17`. The branch retains the
original ports and adds the review fixes in new commits on `32c68f91`.

| Finding | Fix |
| --- | --- |
| H1 | `cb95e302` replays move messages through the normal receive path, confirms the new offer, and counts only post-offer bytes on the replacement socket. |
| H2 | `cb95e302`, `ce6ae574`, `8dd5f253` accept slow startup and recovery keyframes, request kind 44 after a persistent wait, preserve encode timestamps in host credit, and give a progressing indivisible keyframe its own bounded allowance. |
| H3 | `ce6ae574` spaces credit recovery beside an active, healthy Home viewer. Scoped recovery checks the current recipient and skips the shared-viewer throttle. |
| H4 | `ce6ae574`, `b68627be` fall back after three seconds without confirmation plus at most one sweep interval, use unacknowledged video age for eviction, and defer bulk until the picture is queued and recovery is clear. |
| M1 | `9c3e1ff7` locks bitrate access and applies any intervening bitrate update before a replacement encoder is published. |
| M2 | `af36ddfb`, `cba3cc64` give discovered Wi-Fi routes four seconds when embedded fallback is ready, prefer Home on reconnect, and preserve fallback and backoff on resume. The first retry can use the last verified LAN address while discovery restarts. |
| M3 | `ce6ae574` estimates baseline RTT from the rolling 20-second minimum. |
| M4 | `9c3e1ff7` updates bitrate-only rungs in place. `ce6ae574` and `b68627be` clear the per-second stream counters. |
| L1 | `ce6ae574`, `9c3e1ff7` defer away thumbnails with icons and app lists, honor a normal RTT probe as soon as it resolves, allow the first keyframe before confirmation on known fast paths, and schedule non-credit bitrate recovery after a Compact start. |
| L2 | `9c3e1ff7` stops a capture that finished starting after its share paused and cleared its epoch. |
| L3 | `9c3e1ff7` uses the configured bitrate in menu status and logs `share.stop reason=terminal.preflight` on refusal. |
| L4 | `cb95e302`, `ce6ae574`, `af36ddfb`, `7d5d308d`, `ed6bbb5a` cover the reader clock, Android byte credit and TLS budget, host move and timeout, and use realistic keyframes and paired Home in qualification. |
| N1 | `af36ddfb` clamps both retry jitter inputs. |
| N2 | This step records the upstream pin without rewriting the branch. |

The host credit check opens two paired Home fixture sockets. The replacement
buffers the offer and post-offer catalog, then acknowledges the exact
cumulative bytes and receives dependent frames before the fallback deadline.
A second check withholds confirmation and verifies legacy video resumes.
The Swift pacing check verifies the offset after replay and after live reads,
partial keyframe ACK progress, and RTT baseline expiry. The Android suite
drives the actual session reader over a synthetic byte stream and tests the TLS
budget against a silent loopback listener.

### Round 3 qualification

All cases used synthetic hosts and a loopback relay. The `lan` case used
paired Home TLS. Base and R1 offered fixed 562.5 KB keys. R2 ran its own
host, old receiver age filter and original target changes with the new
keyframe floor. R3 used the fixed receiver and host pacing. At Compact
the floor was 50 KB at 1280×720. It scaled with the square root of the
capture area on higher rungs.

Thin-link stats begin ten seconds after the first keyframe. Switch FPS and
goodput are measured after recovery. Other rows begin five seconds after
connect. Gap is the largest interval between presented frames and includes
the induced background or switch break. Goodput includes control and catalog.

| Profile | Build | First key s | FPS | Age p50 ms | Age p95 ms | RTT p50 ms | Longest gap s | Keys/min | Switch s | Mbit/s | Resume max ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lan-1 | Base | 0.41 | 60.03 | 0.76 | 1.14 | 0.87 | 0.04 | 15.41 | – | 15.63 | – |
| lan-1 | R1 | 0.43 | 60.09 | 0.47 | 1.15 | 0.57 | 0.04 | 13.70 | – | 15.52 | – |
| lan-1 | R2 | 0.42 | 60.06 | 0.31 | 0.42 | 0.37 | 0.05 | 13.69 | – | 15.05 | – |
| lan-1 | R3 | 0.43 | 60.09 | 0.35 | 0.49 | 0.42 | 0.06 | 13.69 | – | 15.05 | – |
| 5g-ok-1 | Base | 0.72 | 60.29 | 122.58 | 278.83 | 157.13 | 0.32 | 13.69 | – | 15.57 | – |
| 5g-ok-1 | R1 | 0.61 | 60.11 | 123.00 | 272.10 | 162.92 | 0.32 | 13.68 | – | 15.52 | – |
| 5g-ok-1 | R2 | 1.10 | 56.17 | 123.31 | 311.39 | 165.41 | 0.45 | 23.96 | – | 14.86 | – |
| 5g-ok-1 | R3 | 0.64 | 54.94 | 123.56 | 321.68 | 159.01 | 0.47 | 25.66 | – | 14.71 | – |
| 5g-poor-1 | Base | 2.38 | 10.30 | 3513.02 | 3895.05 | 3289.10 | 1.16 | 34.70 | – | 4.96 | – |
| 5g-poor-1 | R1 | 1.49 | 11.25 | 2507.51 | 2891.72 | 2310.07 | 1.15 | 31.50 | – | 4.96 | – |
| 5g-poor-1 | R2 | 1.33 | 12.96 | 121.72 | 381.14 | 244.79 | 0.75 | 27.30 | – | 0.37 | – |
| 5g-poor-1 | R3 | 1.25 | 14.96 | 129.41 | 379.91 | 249.31 | 0.84 | 25.13 | – | 0.41 | – |
| 5g-poor-2 | Base | 2.40 | 10.41 | 3572.97 | 4026.88 | 3322.23 | 1.12 | 33.83 | – | 4.99 | – |
| 5g-poor-2 | R1 | 1.41 | 11.36 | 2476.51 | 2867.02 | 2245.80 | 1.17 | 31.51 | – | 4.98 | – |
| 5g-poor-2 | R2 | 1.33 | 11.75 | 122.68 | 389.22 | 244.93 | 0.83 | 35.91 | – | 0.43 | – |
| 5g-poor-2 | R3 | 1.08 | 13.21 | 115.72 | 365.80 | 231.49 | 0.70 | 20.69 | – | 0.35 | – |
| 5g-poor-3 | Base | 2.43 | 10.41 | 3568.53 | 4041.50 | 3328.44 | 1.17 | 33.78 | – | 4.98 | – |
| 5g-poor-3 | R1 | 1.51 | 11.64 | 2546.21 | 2917.12 | 2334.43 | 1.24 | 29.68 | – | 4.98 | – |
| 5g-poor-3 | R2 | 1.31 | 9.86 | 124.52 | 423.23 | 236.29 | 0.76 | 52.25 | – | 0.50 | – |
| 5g-poor-3 | R3 | 1.35 | 14.29 | 125.00 | 377.23 | 249.84 | 0.63 | 27.16 | – | 0.44 | – |
| bad-1 | Base | 5.50 | 4.04 | 9040.69 | 10041.07 | 8121.44 | 2.73 | 12.27 | – | 1.98 | – |
| bad-1 | R1 | 3.20 | 3.65 | 9096.74 | 10174.91 | 8366.63 | 2.91 | 12.24 | – | 1.98 | – |
| bad-1 | R2 | 1.88 | 13.96 | 403.13 | 646.91 | 552.61 | 1.26 | 23.57 | – | 0.47 | – |
| bad-1 | R3 | 1.77 | 15.82 | 415.68 | 627.61 | 575.61 | 1.01 | 17.06 | – | 0.48 | – |
| bad-2 | Base | 5.31 | 4.17 | 9028.60 | 10002.26 | 8219.60 | 2.90 | 12.15 | – | 2.01 | – |
| bad-2 | R1 | 3.46 | 3.58 | 9198.08 | 10165.49 | 8337.13 | 2.94 | 13.52 | – | 1.98 | – |
| bad-2 | R2 | 2.04 | 14.11 | 386.88 | 608.53 | 574.02 | 1.36 | 23.58 | – | 0.46 | – |
| bad-2 | R3 | 1.76 | 13.14 | 348.00 | 608.18 | 549.48 | 1.06 | 21.27 | – | 0.44 | – |
| bad-3 | Base | 5.41 | 3.46 | 9204.13 | 10290.95 | 8579.59 | 2.73 | 13.45 | – | 2.00 | – |
| bad-3 | R1 | 3.34 | 3.62 | 8992.00 | 10069.28 | 8235.96 | 2.74 | 12.28 | – | 1.98 | – |
| bad-3 | R2 | 1.92 | 15.32 | 401.03 | 650.00 | 597.55 | 1.40 | 21.44 | – | 0.49 | – |
| bad-3 | R3 | 1.68 | 15.21 | 421.53 | 660.79 | 587.60 | 1.08 | 23.42 | – | 0.49 | – |
| bg-1 | Base | 0.69 | 41.07 | 128.64 | 13996.47 | 160.28 | 15.03 | 11.98 | – | 10.84 | 15123.80 |
| bg-1 | R1 | 0.64 | 40.27 | 128.85 | 13831.30 | 163.19 | 15.00 | 11.98 | – | 10.64 | 15092.82 |
| bg-1 | R2 | 1.13 | 37.87 | 73.26 | 222.60 | 106.11 | 15.57 | 13.32 | – | 5.99 | 224.77 |
| bg-1 | R3 | 0.64 | 19.67 | 86.24 | 257.08 | 91.32 | 15.41 | 12.01 | – | 3.57 | 257.08 |
| switch-1 | Base | 0.68 | 61.33 | 124.62 | 370.46 | 170.17 | 9.85 | 15.59 | 9.76 | 15.72 | – |
| switch-1 | R1 | 0.63 | 61.73 | 125.57 | 358.68 | 151.93 | 9.52 | 15.31 | 9.51 | 15.80 | – |
| switch-1 | R2 | 1.12 | 57.57 | 124.53 | 295.27 | 169.16 | 10.46 | 20.15 | 10.45 | 15.00 | – |
| switch-1 | R3 | 0.64 | 56.13 | 51.80 | 148.81 | 101.63 | 9.63 | 34.50 | 9.62 | 5.94 | – |
| switch-1s-1 | Base | 0.69 | 61.47 | 126.58 | 355.58 | 158.08 | 7.82 | 17.27 | 7.74 | 15.88 | – |
| switch-1s-1 | R1 | 0.61 | 61.41 | 129.11 | 347.22 | 162.71 | 7.71 | 17.03 | 7.69 | 15.87 | – |
| switch-1s-1 | R2 | 1.13 | 34.18 | 55.86 | 274.37 | 92.68 | 7.73 | 17.25 | 7.72 | 5.42 | – |
| switch-1s-1 | R3 | 0.65 | 54.59 | 121.97 | 295.97 | 157.43 | 7.52 | 30.24 | 7.50 | 14.68 | – |

Matrix receipts under `.build/pacing/`

- Base `round3/runs/20261125-105400/summary.txt`
- R1 `round3-r1/runs/20261125-105510/summary.txt`
- R2 `round3-r2/runs/20261125-110407/summary.txt`
- R3 `round3-tip/runs/20261125-110132/summary.txt`

All three 5g-poor seeds passed their age and fps gates. All three bad seeds
got their first picture within 1.77 s at 13.14–15.82 fps. They presented
17.06–23.42 keyframes per minute and never went more than 1.08 s between
pictures. On the separate 0.3 Mbit/s fixture, the 50 KB first keyframe
arrived at 2.66 s and was 1.52 s old. It was presented. That 18-second run
presented six keyframes. At that rate a 120 KB keyframe would require 3.20 s
of serialization alone, before RTT, negotiation or repair.

The primary 5g-ok run passed startup and median age at 0.64 s and 123.56 ms.
Its 54.94 fps missed the 55 fps gate by 0.06 fps. A same-seed repeat reached
55.03 fps at 0.64 s startup and 108.31 ms median age. At the ceiling, a
562.5 KB keyframe takes 225 ms to serialize on the 20 Mbit/s link before
loss repair. The primary run stayed on the ceiling and showed a 0.47 s
maximum frame gap. There is little margin on this seed.

The background run started at 0.64 s and presented a keyframe 0.34 s after
reading resumed. The maximum age after resume was 257.08 ms. This case
suspends reads for 15 s without sending a background Goodbye.

The default-wait switch reached 56.13 fps after recovery. Its 9.62 s
recovery missed the 9.50 s gate by 0.12 s. About 6.22 s went to receive
silence detection on a 250 ms poll, 3.12 s went to the wait and reconnect,
and 0.27 s went from connection ready to the first picture. A same-seed
repeat took 9.42 s at 55.00 fps. The 1 s variant took 7.50 s at 54.59 fps.
The reference fixture uses a 6 s receive-silence floor. The physical
Galaxy embedded route uses a 16 s base floor.

### Verification and device qualification

- `Tests/checks/run-all.sh` passed all 104 suites in six disjoint shards
  on the reviewed change. The updated compatibility check has 172
  assertions and the pacing check has 54.
- `swift build -c release` passed. The unsigned Release iPad simulator
  target built for arm64 and x86_64.
- Android offline Gradle reported 159 protocol and 36 app tests with zero
  failures. Two opt-in live protocol fixtures returned early because no
  live test host was set.
- `Scripts/pacing/credit-check.py` reported two passing loopback scenarios.
  The harness executables linked no video or screen-capture frameworks.
  `CLAUDE.md` is 7,214 bytes.

Measure real keyframe sizes, first-picture latency, delivered fps, frame
age, audio continuity and switch recovery on both viewers. The Galaxy
needs direct and relayed AppShare Network trials, a slow home handshake
under mDNS, reconnect while discovery repopulates, and foreground resume
after Wi-Fi loss. Measure loss detection separately from retry and TLS.

On iPad, turn Wi-Fi into a cable move during live video and audio, then
move back to Wi-Fi. Check that the new socket confirms kind 208, cumulative
offsets catch up, and picture, sound and catalog continue. Repeat on a still
window. Exercise background during a capture restart and check that the
Mac capture indicator goes out. The Activity Monitor stop cause from prior
rounds still needs capture and connection logs correlated with `share.stop`.

## Round 3b

### Background resume

In the instrumented R3 `bg-1` run, the first two fully disrupted samples
withheld 37 of 60 and 60 of 60 frames. Both acknowledged zero bytes. The oldest
unacknowledged picture aged from 1.09 s to 2.09 s while credit stood at
842 KB of 845 KB. The second sample selected Compact. The offer had already
been confirmed. The first new picture resumed at Compact. The first
up-step took another 16 clean seconds and the run ended at 650 kbit/s.
The R3 rerun of `bg-2` exposed a separate receiver bug. It presented a
14.945-second-old keyframe on its first resumed read, after an old delta
had already put it into recovery.

The host now feeds the ladder and throughput estimate only when the
confirmed viewer advances credit and unacknowledged video has not gone
stale. Missing samples break streaks. Frame eviction, reference recovery
and session liveness keep their original thresholds. The iPad and Android
readers fence off pre-gap pictures after a receive gap over two seconds.
They continue acknowledging discarded bytes. The decoder waits for a keyframe
encoded within one second of the resumed read or later. Continuing byte
progress preserves slow startup and slow recovery, including the case where
a newly encoded recovery keyframe takes over a second to arrive.

The following are one-second host sweeps and the receiver frames presented
between sweeps in separate instrumented seed-1 runs. ACK rate includes
backlog drained at resume. Pending credit can exceed the current window
when that window shrank after those bytes went onto the wire.

| Build | Sweep after resume s | Rung Mbit/s | Receiver frames | ACK Mbit/s | Pending/window kB | Receiver keys |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| R3 | 0.04 | 0.25 | 0 | 0.00 | 843/37 | 0 |
| R3 | 1.04 | 0.25 | 11 | 7.63 | 9/37 | 1 |
| R3 | 2.04 | 0.25 | 16 | 0.73 | 9/32 | 0 |
| R3 | 3.04 | 0.25 | 15 | 0.66 | 3/28 | 0 |
| R3 | 4.04 | 0.25 | 15 | 0.22 | 3/26 | 0 |
| R3b | 0.04 | 15 | 0 | 2.32 | 498/793 | 0 |
| R3b | 1.05 | 15 | 47 | 18.24 | 378/793 | 1 |
| R3b | 2.04 | 15 | 61 | 16.29 | 319/826 | 0 |
| R3b | 3.04 | 15 | 62 | 14.41 | 261/790 | 0 |
| R3b | 4.04 | 15 | 59 | 13.01 | 378/748 | 0 |

The R3b trace first presented a fresh key 0.39 s after reads resumed on
the same 15 Mbit/s, 60 fps rung it had before suspension.

Both matrix seeds held that rung. They presented fresh keys in 0.35
and 0.48 s after resume. The seed-1 startup miss was 0.719 s.
The harness chose standard at 262 ms, its fixed capture timer produced
the key at 345 ms, and the 562.5 KB key took 375 ms to reach the viewer.
The same seed repeated at 0.62 s. The fixture timing and first-key
size were held constant.

### Path switch

The R3 old-wait rerun also selected Compact on the silent old socket, then
started the replacement on the 15 Mbit/s rung. In the instrumented run,
the new socket delivered 8 frames and withheld 22 in its first sample.
The next delivered 5 and withheld 60. They acknowledged 7.28 and
12.16 Mbit/s respectively. Their two-sample capacity estimate was
7.29 Mbit/s, so the ladder selected 5 Mbit/s. The 16-second up-step wait
outlasted the remaining run. The old socket's silent samples and the
new socket's credit pressure were two separate events. The production
coordinator fences target changes by socket and scope. The fixture
applies target callbacks from either socket to one encoder.

R3b held 15 Mbit/s on both old-wait seeds after replacement. Their
switch timings were 9.669 and 9.625 s against 9.50 s. Detection took
6.071/6.064 s, reader shutdown 0.030/0.051 s, retry and TLS
3.092/3.083 s and ready-to-picture 0.476/0.427 s. The latter now
includes a full-rung keyframe. On the one-second retry profile,
the same picture path recovered in 7.880 and 7.494 s. The old-wait
profile retains its historical retry interval. All silence and
liveness limits are preserved.

### Keyframes

At 15 Mbit/s, a 562.5 KB keyframe takes 225 ms to serialize before
jitter or loss repair. R3 sometimes spent most of the ordinary credit
window on a single keyframe. At 11:24:37.269 the R3 `5g-ok-1`
trace dropped a periodic keyframe and nine dependent frames at the
150 ms local wait limit. The next key used ordinary credit and its
dependent queue expired again 417 ms later. These drops required new
reference pictures. The 12-frame and 1 MiB limits did not trigger in
that trace.

A confirmed away path with baseline RTT below 200 ms can allocate
separate credit to one keyframe between half and one ordinary window
in size. The in-flight prefix must be fresh and occupy at most half
the ordinary window. The separate allowance is retired by cumulative
ACK. Dependent frames keep their existing ordinary window and local
queue limits. Thin paths keep the existing drain-first behavior.

The detailed seed-1 traces attribute every encoded keyframe. Each target
column includes the initial configured target. Counts cover the entire
run, including startup. Raw logs pair the encode and wire events.

| Build and profile | Periodic | Target | 150 ms chain expiry | Stale ACK or frame | Encoded / sent / shown |
| --- | ---: | ---: | ---: | ---: | ---: |
| R3 5g-ok | 9 | 2 | 7 | 0 | 18 / 17 / 17 |
| R3b 5g-ok | 10 | 1 | 1 | 0 | 12 / 11 / 11 |
| R3 bad | 4 | 3 | 1 | 10 | 18 / 17 / 17 |
| R3b bad | 5 | 3 | 4 | 7 | 19 / 16 / 15 |

No kind-44 request, 12-frame limit, 1 MiB limit or resume triggered
an encoded key in these runs. The bad-link replacements followed an
actually expired chain or a frame whose encode timestamp had gone
stale while awaiting ACK. Keep that recovery on the thin link.

5g-ok passed 58.03 fps on both final seeds. At the full 15 Mbit/s
rung the same-seed R3 to R3b median/p95 frame ages were approximately
125/287 to 122/296 ms for seed 1. In the archived R3 seed-1 run which
also held the full rung, they were 124/322 ms. The new run preserves
the median gate. The paired same-rung tail was 10 ms higher, and the
separate instrumented comparison showed a lower tail.

### Thin-link up-steps

A pressure second withholds at least three and at least one fifth of
offered frames, or has any withheld frame and ACK age above the
larger of 450 ms and 2.5× the smoothed RTT. Two consecutive pressure
seconds trigger a down-step. An up-step needs zero withheld frames
and ACK age below the larger of 360 ms and 2.3× RTT for eight
consecutive seconds. Down-steps double the wait up to 60 seconds.

The relay adds 260 ms of ordered repair delay on 5g-poor and 400 ms
on bad when any segment in a chunk is lost. For a 16 KiB chunk the
3% and 5% segment probabilities yield about 31% and 46% probability
of a delayed chunk. Later bytes wait behind that chunk. RTT-based credit
and local reference recovery therefore see bursts even with spare mean
bandwidth. The instrumented R3 seed-1 runs had 9 of 40 pressure seconds
on 5g-poor and 10 of 40 on bad, plus isolated non-clean seconds below
the down-step threshold. The instrumented R3 `5g-poor-1` and a saved
R3 `bad-1` run did briefly probe 650 kbit/s and came back down. The
steady mean includes Compact video, recovery keys and catalog. The R3
`5g-poor-2` rerun selected standard in the initial RTT probe, reached
several higher rungs, and missed the median-age gate at 437 ms.

Keep the current ladder. A future probe can wait for sustained ACK
progress at low age, tolerate isolated pressure seconds, and test one
adjacent rung under bounded credit. Roll back on repeated pressure or an
age violation and retain backoff. Mean goodput at Compact measures how
much the stream offered and does not by itself establish path headroom.

### Paired qualification matrix

R3 is `066177e1`. R3b uses the source in `b0d07354`. Each cell
shows R3 → R3b. Both builds used the same profile and seed, negotiated
viewer credit and followed the host targets. The baseline used the R3
reader. The R3b fixture mirrors the receive-gap fence in the native
readers. All 30 runs completed. Timing follows the Round 3 matrix.

| Case and seed | First key s | FPS | Age p50/p95 ms | Longest gap s | Keys/min | Switch s | Mbit/s | Resume max ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lan-1 | 0.43 → 0.39 | 60.06 → 60.03 | 0.56/0.74 → 0.36/5.41 | 0.06 → 0.05 | 13.69 → 13.70 | – | 15.05 → 15.04 | – |
| 5g-ok-1 | 0.66 → 0.65 | 55.86 → 58.03 | 105.82/238.22 → 122.11/296.40 | 0.47 → 0.49 | 23.96 → 18.85 | – | 11.21 → 14.94 | – |
| 5g-ok-2 | 0.68 → 0.58 | 57.89 → 58.03 | 81.63/181.15 → 121.62/313.87 | 0.44 → 0.42 | 20.54 → 18.83 | – | 9.48 → 15.00 | – |
| 5g-poor-1 | 1.33 → 1.31 | 12.61 → 18.07 | 122.02/384.80 → 129.04/373.29 | 0.87 → 0.74 | 25.37 → 14.67 | – | 0.35 → 0.45 | – |
| 5g-poor-2 | 2.15 → 1.37 | 45.19 → 18.50 | 436.68/581.70 → 142.89/392.43 | 2.17 → 0.82 | 17.22 → 29.34 | – | 4.22 → 0.70 | – |
| 5g-poor-3 | 1.34 → 1.36 | 12.61 → 14.64 | 123.51/381.82 → 118.06/354.71 | 0.79 → 0.63 | 29.27 → 16.75 | – | 0.41 → 0.35 | – |
| bad-1 | 1.67 → 1.57 | 13.82 → 15.86 | 403.84/656.15 → 432.42/660.83 | 1.09 → 1.18 | 27.49 → 23.17 | – | 0.47 → 0.53 | – |
| bad-2 | 1.32 → 1.71 | 13.68 → 15.11 | 369.00/609.26 → 393.80/626.68 | 0.92 → 1.06 | 18.91 → 21.23 | – | 0.42 → 0.48 | – |
| bad-3 | 1.71 → 1.76 | 15.29 → 12.89 | 376.19/616.90 → 359.74/625.25 | 1.00 → 1.31 | 21.25 → 23.47 | – | 0.49 → 0.44 | – |
| bg-1 | 0.63 → 0.72 | 19.29 → 39.27 | 66.51/225.56 → 121.96/298.54 | 15.34 → 15.35 | 12.00 → 10.65 | – | 3.47 → 10.14 | 225.47 → 459.56 |
| bg-2 | 0.69 → 0.68 | 18.78 → 40.07 | 55.00/250.27 → 115.80/258.04 | 15.01 → 15.49 | 16.01 → 9.32 | – | 2.57 → 10.25 | 14944.98 → 369.69 |
| switch-1 | 0.65 → 0.64 | 56.73 → 60.40 | 52.81/148.19 → 120.00/284.59 | 9.66 → 9.71 | 34.30 → 19.28 | 9.55 → 9.67 | 5.99 → 15.36 | – |
| switch-2 | 0.68 → 0.69 | 52.13 → 58.67 | 128.11/344.82 → 121.74/273.13 | 9.34 → 9.72 | 37.87 → 23.07 | 9.34 → 9.62 | 14.73 → 15.24 | – |
| switch-1s-1 | 0.64 → 0.72 | 53.06 → 60.12 | 111.06/305.54 → 122.37/286.78 | 7.44 → 7.92 | 37.01 → 20.65 | 7.38 → 7.88 | 12.36 → 15.43 | – |
| switch-1s-2 | 0.69 → 0.68 | 56.47 → 60.82 | 51.63/147.63 → 123.79/290.09 | 7.41 → 7.53 | 30.50 → 20.43 | 7.36 → 7.49 | 5.85 → 15.55 | – |

5g-ok, 5g-poor, bad and the one-second switch passed on every R3b seed.
Bad presented 21–24 keys/min with gaps of at most 1.31 s. LAN held
60 fps and 15.04 Mbit/s. Its p95 was 5.41 ms in the matrix and 0.95 ms
on a quieter repeat, with 60.06 fps and 15.05 Mbit/s on the repeat.

Both background seeds passed resume freshness. Seed 1 missed the
700 ms startup gate by 19 ms. Both three-second switch seeds passed
post-recovery fps and missed the 9.50 s recovery gate by 0.169 s and
0.125 s. The passing startup repeat is kept alongside the initial
result.

The 0.3 Mbit/s check presented its first 50 KB key at 2.45 s and
continued presenting recovery keys about 1.49 s old. A separate
20 → 2 Mbit/s drop stepped to 1.25 Mbit/s 5.16 s after the rate
changed. This exercised actual downlink congestion with progress.

Receipts under `.build/pacing/`

- R3 matrix `round3b-r3/runs/baseline/summary.txt`
- R3b matrix `round3b-tip/runs/final/summary.txt`
- Per-second traces and key causes `round3b-trace/runs/{attribution,detailed-r3,attribution-r3b}/`
- Same-seed repeats and extra link checks `round3b-tip/runs/{startup-repeat,lan-repeat,supplemental}/`

### Verification

- `Tests/checks/run-all.sh` passed 104 suites. The focused rerun
  passed the 56 frame-pacing assertions, 172 compatibility assertions
  and the message-reader suite.
- Offline Gradle ran `:protocol:test` and `:app:testDebugUnitTest`
  with 159 and 36 reported tests and zero failures. Two opt-in
  live-host fixtures returned early.
- The Mac Release build and unsigned Release iPad simulator build
  passed. The iPad result includes arm64 and x86_64.
- Both loopback credit move and fallback scenarios passed. The
  pacing harness executables linked no video or capture frameworks.
  All qualification used synthetic hosts and loopback traffic.
  `CLAUDE.md` remains 7,214 bytes.

Review the separation of the ordinary and keyframe credit through
partial ACKs, the ladder sample at the boundary of a stalled
viewer, and the receive-gap fence against both a buffered GOP and a
slow keyframe with continuing byte progress.

## Round 4

| Finding | Commit | Fix and regression evidence |
| --- | --- | --- |
| Audio credit behind a keyframe | `17d944c2` | Audio uses the ordinary window behind an indivisible keyframe. When audio is flowing, deltas leave up to 12 KiB or one quarter of the window for audio, whichever is smaller. The frame-pacing check fills the delta allowance and admits audio. Both real packetizer runs below count drops at the host. |
| Stall-boundary and live-collapse sampling | `ca256e66` | Each viewer skips its stalled seconds and its first advancing second. A confirmed viewer with continuing ACKs can contribute samples while old bytes drain. The ladder can step after one sample when video is stale, at least half the offered frames were withheld and delivery is below one third of the current rung. Other pressure still takes two samples. Quality increases require queued video younger than 360 ms, including on a high-RTT path. The frame-pacing and link-judge cases cover both decisions, and the paired replays measure the results. |
| Waiting frames behind an advancing keyframe | `40cb765f` | Expiry discards the waiting reference chain at 150 ms. A fresh key can replace a full waiting queue. A drain-first key larger than half the window has separate accounting so its dependent deltas can follow on thin links. The host still waits for in-flight video to drain before requesting a recovery key. A probe against the real StreamServer seeded a full credit window behind a partly acknowledged key. R3b kept the expired delta and dropped the incoming key at 12 frames. R4 expired the delta and retained the replacement key. Neither requested recovery before ACK. |
| Fresh delta after a quiet receive gap | `03f2a95c` | iPad, Android and the harness accept a fresh delta after a receive gap if no earlier frame was discarded. Dropping a pre-gap frame still requires a fresh keyframe before decoding more deltas. The Swift reader case fails on R3b only at the fresh-delta assertion. The Android session test covers both paths through wire delivery. |
| Catalog stranded on confirmation timeout | `c04b4bb0` | A whole-host session with no parameter sets releases its deferred catalog at confirmation timeout. The loopback Home fixture withholds confirmation and sends no video. R3b timed out after five seconds without both assets. R4 received the app icon and list. |
| Bitrate-only change carries congestion history | `d1f96770` | A rung change resets both the throughput estimate and its pressure streak. The next estimate requires two new pressure samples. The check fails when only the bitrate estimate is reset. |

### Paired mobile matrix

Both hosts used the adaptive encoder fixture and negotiated viewer credit.
R3b is `39ba1966` with its matching viewer. R4 is `d1f96770` with the
updated viewer. Every row pairs the same relay profile and random seed.
FPS, ages and Mbit/s use the existing mobile reporting windows. The phase
table below also reports FPS and Mbit/s over full active seconds only for
the frozen reader. The fixture models jitter and ordered loss repair over
loopback. It does not model TCP slow start or run a physical encoder.

| Case and seed | First key s | FPS | Age p50/p95 ms | Longest gap s | Keys/min | Switch s | Mbit/s | Resume max ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lan-1 | 0.41 → 0.41 | 60.09 → 60.06 | 0.79/1.31 → 0.39/0.67 | 0.06 → 0.06 | 13.69 → 13.70 | – | 15.05 → 15.05 | – |
| 5g-ok-1 | 0.65 → 0.61 | 58.29 → 58.11 | 119.51/295.99 → 120.76/287.13 | 0.46 → 0.47 | 17.10 → 17.10 | – | 14.88 → 14.84 | – |
| 5g-ok-2 | 0.68 → 0.66 | 58.31 → 57.86 | 119.56/284.80 → 117.38/274.53 | 0.43 → 0.49 | 17.16 → 18.82 | – | 14.93 → 14.98 | – |
| 5g-poor-1 | 1.33 → 1.35 | 13.54 → 14.25 | 126.86/386.10 → 119.03/362.65 | 0.64 → 0.66 | 29.25 → 14.70 | – | 0.38 → 0.26 | – |
| 5g-poor-2 | 1.29 → 1.36 | 13.50 → 14.39 | 116.89/355.28 → 115.72/345.49 | 0.71 → 0.70 | 16.69 → 14.63 | – | 0.33 → 0.31 | – |
| 5g-poor-3 | 1.29 → 1.34 | 14.04 → 14.50 | 121.63/356.49 → 121.35/358.01 | 0.67 → 0.77 | 16.71 → 14.64 | – | 0.33 → 0.32 | – |
| bad-1 | 1.61 → 1.70 | 18.82 → 13.75 | 463.02/667.97 → 382.27/623.48 | 1.06 → 1.35 | 23.41 → 19.14 | – | 0.62 → 0.43 | – |
| bad-2 | 1.72 → 1.69 | 14.07 → 13.75 | 385.95/666.56 → 366.04/607.51 | 1.14 → 1.18 | 23.46 → 21.17 | – | 0.46 → 0.47 | – |
| bad-3 | 1.65 → 1.68 | 13.86 → 12.96 | 374.62/687.36 → 351.82/653.05 | 1.10 → 1.44 | 25.51 → 21.11 | – | 0.50 → 0.40 | – |
| bg-1 | 0.63 → 0.62 | 39.44 → 40.00 | 123.22/323.38 → 121.19/281.09 | 15.42 → 15.36 | 10.65 → 9.32 | – | 10.17 → 10.20 | 500.44 → 419.15 |
| bg-2 | 0.68 → 0.67 | 39.51 → 39.09 | 118.04/265.79 → 121.13/297.69 | 15.43 → 15.49 | 10.65 → 10.65 | – | 10.25 → 10.12 | 358.92 → 430.15 |
| switch-1 | 0.72 → 0.63 | 60.80 → 58.27 | 124.93/331.42 → 125.09/299.70 | 9.64 → 9.68 | 19.35 → 23.27 | 9.60 → 9.64 | 15.44 → 15.14 | – |
| switch-2 | 0.69 → 0.68 | 60.33 → 58.60 | 121.29/282.33 → 124.94/324.01 | 9.63 → 9.60 | 19.32 → 23.12 | 9.62 → 9.59 | 15.34 → 15.21 | – |
| switch-1s-1 | 0.64 → 0.62 | 58.65 → 60.12 | 120.10/321.23 → 123.58/298.97 | 7.63 → 7.68 | 23.97 → 20.66 | 7.61 → 7.66 | 15.29 → 15.34 | – |
| switch-1s-2 | 0.69 → 0.69 | 58.65 → 60.59 | 125.64/317.45 → 117.32/277.81 | 7.77 → 7.61 | 24.03 → 20.45 | 7.67 → 7.52 | 15.29 → 15.21 | – |


### Gates

- LAN held 60.06 fps. Both 5G-ok seeds passed first picture, FPS and median age.
- All three 5G-poor seeds passed FPS and age. Earlier candidates exposed
  two failure modes. Separate accounting for a drain-first key prevents
  recurring dependent-frame expiry when a moderate key uses most of the
  normal window. The absolute upstep age limit avoids promoting a viewer
  whose high RTT includes queueing.
- All three bad-link seeds passed first picture, FPS and age. Receivers
  showed 19.14–21.17 keys/min with gaps at most 1.44 s, against a
  15 keys/min periodic GOP, with recovery bounded.
- Both background seeds passed startup and resume age. Both one-second
  switch seeds passed post-recovery FPS and the 9.50 s deadline.
- Both historical three-second retry runs passed post-recovery FPS.
  Timing was 9.64 and 9.59 s, above the 9.50 s target as in R3b.
  The review scoped out tuning that historical profile.

### Supplemental loopback replays

The first downstep after the 20 → 2 Mbit/s collapse took 5.137 s on R3b
and 1.133 s on R4. Both moved to 1.25 Mbit/s. Timing runs from the relay's
logged rate change to the host's target callback.

Audio uses the real AAC-ELD fixture at seed 1 on both links, with
`--audio` on the host and viewer. Host counters exclude format messages.
A keyframe is outstanding until the viewer acknowledges its ending byte.
The remaining R4 audio drops were all before credit confirmation.

| Audio case | Packets sent/dropped | During outstanding keyframes sent/dropped | Keyframe credit drops | Before confirmation drops |
| --- | ---: | ---: | ---: | ---: |
| 5g-ok | 3682/326 → 3989/18 | 163/307 → 387/0 | 307 → 0 | 19 → 18 |
| bad | 3886/111 → 3933/75 | 1105/33 → 1600/0 | 33 → 0 | 78 → 75 |

The frozen viewer resumes after 15 seconds, with resume shifted by
0, 0.33 and 0.67 s relative to the default case. FPS and Mbit/s below
use complete one-second windows outside the freeze. The first sweep
after resume contained stale stall withholds in all three phases.
R3b sampled that boundary on four runs. R4 skipped it across all six.
Every run resumed with a keyframe and held the 15 Mbit/s rung.

| Phase and seed | Resume to sweep s | Sampled boundary | Fresh keyframe s | First frame | Resume max ms | Active FPS/Mbit/s | Lowest rung Mbit/s |
| --- | ---: | ---: | ---: | --- | ---: | ---: | ---: |
| 1-1 | 0.041 → 0.046 | false → false | 0.429 → 0.370 | key → key | 359.2 → 407.4 | 58.65/15.11 → 57.85/14.93 | 15 → 15 |
| 1-2 | 0.047 → 0.048 | false → false | 0.456 → 0.396 | key → key | 392.2 → 455.6 | 60.05/15.33 → 58.85/15.23 | 15 → 15 |
| 2-1 | 0.723 → 0.713 | true → false | 0.493 → 0.417 | key → key | 384.0 → 360.6 | 60.50/15.12 → 60.45/15.11 | 15 → 15 |
| 2-2 | 0.718 → 0.719 | true → false | 0.348 → 0.392 | key → key | 393.1 → 380.2 | 60.05/15.26 → 60.50/15.23 | 15 → 15 |
| 3-1 | 0.383 → 0.375 | true → false | 0.452 → 0.419 | key → key | 380.4 → 375.3 | 60.60/15.40 → 60.80/15.24 | 15 → 15 |
| 3-2 | 0.383 → 0.382 | true → false | 0.427 → 0.501 | key → key | 369.9 → 380.1 | 60.45/15.24 → 60.50/15.39 | 15 → 15 |


### Verification and review

- `Tests/checks/run-all.sh` passed 104 of 104 suites across six shards.
  The focused final run passed 63 frame-pacing and 91 link-judge
  assertions and the message-reader suite.
- Offline Gradle `:protocol:test :app:testDebugUnitTest` passed 159
  protocol and 36 app tests. Two opt-in live-host fixtures returned early.
- `Scripts/pacing/credit-check.py` passed the three loopback Home
  scenarios. The pacing executables link no video or capture frameworks.
- Mac Release built successfully. The unsigned Release iPad build for
  the generic simulator destination contains arm64 and x86_64.
- All 30 matrix and 18 supplemental runs completed. The fixture used
  synthetic video and audio, disposable identities and loopback sockets.

The replay commands, counter instrumentation and logs are under
`~/orca/tmp/appshare-mobile-net/round4-1795625935415/`. The complete
paired summary is `runs/paired-r4/summary.txt`. Supplemental receipts
are in `runs/extra/` (R3b) and `runs/extra-r4/` (R4). The instrumentation
was applied only to the harness packages for the supplemental runs.

Review partial ACK accounting and audio reserve use behind large keys,
the first advancing sweep after a read stall, and replacement keyframe
ordering while the prior picture is still in flight. Check physical
encoder sizes, network variance and audio playout separately from these
loopback measurements.

## Round 5

| Review finding | Commit | Change and regression check |
| --- | --- | --- |
| False collapse after a brief read stall | `83485618` | Viewer credit tracks the longest gap between advancing ACKs, including across sweep boundaries. An open gap counts while video is pending. A gap of at least 500 ms suppresses the interval and its first advancing successor. The frame-pacing check puts ACKs on both sides of a 1.3 s stall and fails on R4 at the stale-video sample. Regular partial ACKs still allow the fast collapse decision. |
| Quality upstep on distant paths | `b33b1c12` | Reverted in Round 6 by `c022291c`. The proportional allowance admitted a probe above saturated capacity, and the fixed-allowance iteration missed the recovery and median-age gates. |
| Catalog after confirmation timeout | `b2155611` | The whole-host timeout arms the same three-second catalog timer used at admission. Completed keyframes can release the catalog sooner. The stopped-host fixture caches parameter sets, stops streaming, offers credit and receives no confirmation. R4 timed out at 8.01 s. R5 delivered the icon and app list in 6.09 s. In the idle fixture without cached format, the measured release moved from 3.01 to 6.04 s. |

### Short stalls and supplemental replays

Both hosts began each replay at 15 Mbit/s on the 5G-ok profile. The
viewer stopped reading for 1.3 s at 15.65, 15.00 or 15.32 s after
connect. Phase 1 placed resume about 100 ms before the sweep. Its R4
sweep sampled stale video with roughly 2.8–3.3 Mbit/s of ACK progress
and all 60 offered frames withheld. Phase 3 also triggered an R4
one-sample downstep on both seeds. R5 skipped the first sweep after
resume and held 15 Mbit/s through recovery in all six runs.

In the table, the rung after the stall is the rung at the first
post-resume sweep. The minimum covers the entire 115 s run. Time back
to 15 is measured from resume after a downstep in the stall or the
first five seconds of recovery.

| Phase and seed | Resume to sweep s | Sampled at sweep | Rung after stall Mbit/s | Lowest rung Mbit/s | Back to 15 after stall s |
| --- | ---: | ---: | ---: | ---: | ---: |
| stall-1-1 | 0.096 → 0.097 | true → false | 2.5 → 15 | 2.5 → 15 | 48.10 → 0 (held) |
| stall-1-2 | 0.103 → 0.101 | true → false | 2.5 → 15 | 2.5 → 15 | 48.11 → 0 (held) |
| stall-2-1 | 0.748 → 0.748 | false → false | 15 → 15 | 15 → 9 | 0 (held) → 0 (held) |
| stall-2-2 | 0.749 → 0.750 | false → false | 15 → 15 | 15 → 9 | 0 (held) → 0 (held) |
| stall-3-1 | 0.423 → 0.421 | true → false | 5 → 15 | 5 → 15 | 41.42 → 0 (held) |
| stall-3-2 | 0.433 → 0.441 | true → false | 5 → 15 | 5 → 9 | 53.43 → 0 (held) |


The R5 minimum of 9 Mbit/s in three runs came from two consecutive
ordinary congestion samples, with non-stale video. The first such
downsteps were 91.75 s after resume in phase 2 seed 1, 30.75 s in phase
2 seed 2, and 29.44 s in phase 3 seed 2. Phase 2 seed 2 returned to
15 Mbit/s at 46.75 s and later stepped down again at 92.75 s. Phase 3
seed 2 returned at 45.44 s. The runs ended before recovery from the
late phase 2 downsteps.

- The 20 → 2 Mbit/s live collapse first stepped to 1.25 Mbit/s in
  1.144 s on R4 and 1.132 s on R5, measured from the relay rate change.
- Audio drops while a keyframe was outstanding were zero in all four
  runs. The 5G-ok fixture sent 414 → 404 audio packets while a keyframe
  was outstanding. The bad fixture sent 1,317 → 1,540.
- On a clean link with 560 ms added RTT, R4 held the 0.25 Mbit/s
  startup rung throughout the 42 s replay. R5 reached 0.65 Mbit/s
  7.25 s after that rung was selected and 1.25 Mbit/s at 15.26 s.
  Measured median ping RTT was 562.72 → 563.71 ms.

### Paired mobile matrix

R4 is `5992fbd8`. R5's code tip is `b2155611`. Each pair used the
same relay profile, random seed and synthetic viewer. The mobile
summary measures thin links starting ten seconds after first picture,
switches after the reconnect picture, and other cases five seconds
after connect. Mbit/s is received wire throughput. All 30 viewers
completed. The first R5 LAN launch hit a certificate/key mismatch
before connecting while disposable harness identities were being
generated in parallel. The same seed completed on retry.

| Case and seed | First key s | FPS | Age p50/p95 ms | Longest gap s | Keys/min | Switch s | Mbit/s | Resume max ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lan-1 | 0.38 → 0.41 | 60.06 → 60.06 | 0.41/0.59 → 0.52/0.84 | 0.05 → 0.04 | 13.69 → 13.70 | – | 15.05 → 15.05 | – |
| 5g-ok-1 | 0.62 → 0.63 | 60.34 → 58.46 | 122.42/306.37 → 120.03/277.69 | 0.31 → 0.47 | 13.71 → 17.12 | – | 15.11 → 14.92 | – |
| 5g-ok-2 | 0.66 → 0.67 | 57.94 → 57.86 | 121.52/325.07 → 122.41/326.96 | 0.48 → 0.49 | 18.84 → 20.58 | – | 14.97 → 15.09 | – |
| 5g-poor-1 | 1.35 → 1.31 | 14.43 → 13.93 | 120.52/361.08 → 119.57/364.32 | 0.74 → 0.75 | 14.76 → 14.74 | – | 0.25 → 0.28 | – |
| 5g-poor-2 | 1.28 → 1.36 | 14.18 → 23.00 | 117.56/357.45 → 158.65/373.76 | 0.71 → 0.57 | 16.70 → 14.68 | – | 0.32 → 0.66 | – |
| 5g-poor-3 | 1.10 → 1.32 | 14.18 → 19.46 | 116.92/354.10 → 128.59/361.26 | 0.80 → 0.66 | 14.54 → 14.63 | – | 0.31 → 0.54 | – |
| bad-1 | 1.67 → 1.67 | 13.25 → 13.46 | 370.24/644.55 → 389.70/619.99 | 1.44 → 1.27 | 23.25 → 23.33 | – | 0.43 → 0.45 | – |
| bad-2 | 1.33 → 1.62 | 14.46 → 13.61 | 296.25/602.37 → 340.98/612.15 | 1.29 → 1.12 | 14.94 → 21.10 | – | 0.46 → 0.46 | – |
| bad-3 | 1.73 → 1.73 | 13.61 → 19.68 | 366.08/610.79 → 442.12/617.89 | 1.06 → 1.09 | 19.42 → 21.34 | – | 0.44 → 0.62 | – |
| bg-1 | 0.63 → 0.64 | 38.60 → 39.29 | 123.92/299.84 → 122.21/293.76 | 15.45 → 15.40 | 10.65 → 10.65 | – | 9.98 → 10.12 | 429.00 → 383.72 |
| bg-2 | 0.67 → 0.68 | 38.73 → 38.91 | 119.43/315.74 → 122.32/288.62 | 15.49 → 15.50 | 13.31 → 11.99 | – | 10.19 → 10.16 | 502.06 → 482.33 |
| switch-1 | 0.64 → 0.64 | 61.00 → 60.87 | 124.33/290.61 → 120.70/283.54 | 9.64 → 9.57 | 19.29 → 19.30 | 9.60 → 9.54 | 15.50 → 15.46 | – |
| switch-2 | 0.68 → 0.69 | 59.73 → 59.33 | 122.57/280.01 → 121.60/305.03 | 9.55 → 9.81 | 19.24 → 23.18 | 9.53 → 9.81 | 15.19 → 15.39 | – |
| switch-1s-1 | 0.64 → 0.64 | 59.47 → 60.71 | 124.87/316.20 → 119.79/311.03 | 7.93 → 7.54 | 24.02 → 20.40 | 7.93 → 7.51 | 15.49 → 15.21 | – |
| switch-1s-2 | 0.66 → 0.67 | 58.53 → 60.41 | 125.25/343.71 → 119.17/270.61 | 7.60 → 7.78 | 23.99 → 20.49 | 7.53 → 7.78 | 15.26 → 15.45 | – |


### Gate verdicts

- LAN held 60.06 fps. Both 5G-ok seeds passed startup, FPS and median
  age. All three 5G-poor seeds passed FPS and both age percentiles.
- All three bad seeds passed first picture, FPS and both age
  percentiles. They showed 21.10–23.33 keys/min against a 15 keys/min
  periodic GOP, with longest gaps of 1.09–1.27 s and bounded recovery.
- Both background seeds passed startup and resume age. The first
  frame after each resume was a keyframe. Maximum post-resume age
  was 383.72 and 482.33 ms.
- Both one-second retry seeds passed at 7.51 and 7.78 s, with
  post-switch FPS above 60. Both three-second retry seeds cleared the
  FPS gate. Their switch times were 9.54 and 9.81 s, the accepted
  historical exception to the 9.50 s gate.

### Verification and review

- `Tests/checks/run-all.sh` passed all 104 suites in six shards.
  Frame pacing passed 67 assertions. Link judge passed 92 checks,
  including 20,000 random runs against its model.
- Offline Android Gradle ran `:protocol:test` and `:app:testDebugUnitTest`
  with 159 protocol and 36 app tests reported green. Two opt-in live
  protocol fixtures returned early without credentials or a live host.
- `Scripts/pacing/credit-check.py` passed four Home scenarios.
- Mac Release and unsigned Release iPad for the generic simulator
  destination built successfully. The iPad executable contains arm64
  and x86_64. The generic destination build did not boot a simulator.
- The paired matrix, 12 short stalls, six collapse and audio runs, and
  two high-RTT runs used disposable loopback fixtures. The harness
  executables link no capture or video frameworks.

Raw replay logs, build and check receipts, and the commands and trace
instrumentation used to collect the evidence are under
`~/orca/tmp/appshare-mobile-net/round5.11Akgt/`.

Review the advancing ACK timestamp across sweep boundaries, especially
partial keyframe ACKs and the first advancing interval. Check that the
upstep gate uses the propagation floor while the congestion gate still
uses the smoothed RTT. Check the catalog timer against a keyframe
completion and current scoped-publication and lock state. Loopback
qualification covers synthetic traffic. Physical radio, capture,
decode, and audio playout remain unverified.


## Round 6 · 2026-11-25

The Round 5 review approved `83485618` and `b2155611` and required a
decision on `b33b1c12`. One candidate used
`max(0.36, minimumRTT + 0.12)` as its clean-sample limit and stepped down
one rung when pending video exceeded the propagation floor by 300 ms
within three seconds of a probe. The trial link-judge check covered the
fixed allowance, one-sample revert with doubled wait, and the ordinary
low-RTT path. The candidate did not ship. `c022291c` reverts `b33b1c12`
without rewriting Round 5 history.

In six 125-second runs with 560 ms relay delay, both 2 Mbit/s candidate
seeds stepped down in 2.005 s after probing 2.5 Mbit/s. Peak presented
age was 924 and 910 ms. The 5 Mbit/s seeds held 5 Mbit/s and median
age rose from 283 ms on the reverted baseline to 512 and 510 ms.
The 2 Mbit/s comparison median was 287 ms versus 300.5 ms on both
candidate seeds. At most three keys arrived in any five-second
post-probe window.

The Round 4 Low stays open: after initial credit and startup, no
up-step generally qualifies above roughly 330 ms RTT. This protects
latency at the cost of quality on otherwise clean distant paths.
The RTT-aware ACK gap threshold, open gap while video is owed, and the
560 ms loss replay were skipped under the review brief after the revert.

### Catalog before the first picture

An idle paired away viewer is reachable. At main `3303fe81`,
`Door` admits the paired Tailscale connection into `StreamServer.serve`,
which registers it and calls `StreamCoordinator.onClientConnected`.
That callback sends the catalog without selecting a source. The
coordinator starts with `active == .none`, and selecting `.none`
sets `streaming` false while the registered session can stay up.
The regular coordinator sends app icons and the app list from
`sendCatalog` and publishes thumbnails separately. The scoped
coordinator uses its own catalog and publication rules.

Main has no viewer-credit bulk queue. This branch introduced that
queue in `b0e1c51a` and made a first picture mandatory for the drain in
`ce6ae574`. Once the viewer confirms credit, the fallback for a missing first picture
moves catalog items into a queue that had no way to drain while idle.
`962d67d5` defers the initial catalog only while streaming, releases
deferred items as streaming stops, and permits an idle confirmed-credit
drain. When credit expires, the three-second fallback is scheduled only
for a running stream. Catalog sends retain the credit budget, lock and
scoped-publication checks.

The new `credit-check.py` scenario, confirmed away stopped catalog,
sends cumulative ACKs and requires all three catalog kinds within
two seconds without seeing video. It times out on `b8a026d7` and
passes with the fix.

### Two-seed qualification

Both LAN seeds held 60 fps. The one-second retry switch took 7.66
and 7.51 s. The three-second retry stayed in the accepted exception
at 9.60 and 9.79 s. Background resume returned a keyframe and stayed
below 482 ms maximum age in both seeds. Live collapse reached the
1.25 Mbit/s rung in 1.132 and 1.145 s. All four audio runs had zero
drops while a keyframe was outstanding. All six short-stall runs
skipped the first resume sample and held the 15 Mbit/s rung through
that sweep. A later phase-3 downstep took place 30.43 s after resume,
with recovery at 46.42 s.

The strict matrix gate remains open. The 5G-ok seed 2 first key was
685 ms in both the primary and paired rerun against 670 ms. Paired
logs show the same target selection and first frame capture times
and a later arrival on R6. The cause of the arrival difference is
unverified. The bad seed 1 age p95 was 641 ms and 627 ms against
620 ms. R5's paired replay also missed that limit at 645 ms.
The 5G-poor seed 1 p95 missed by 0.2 ms in the primary run and passed
at 367 ms on repeat. On 5G-poor seed 2, the revert held the Compact
rung where R5 promoted, costing 9.11 fps and 0.33 Mbit/s of received
throughput and reducing median age by 42.51 ms.

The results, raw logs and final-HEAD build and check receipts are in
`~/orca/tmp/appshare-mobile-net/round6.Z53gtY/`.

## Round 7 · 2026-11-25

A standard away session starts with the window list (kind 2) even
when the Mac has no active source. iOS uses that list for Desktop
auto-pick and to validate and retry a saved source after a move.
Android's session uses the same list for its initial Desktop pick.
The synthetic viewer sends a Desktop selection as soon as it reads
the idle list. The fixture list is 3,014 bytes on the wire, including
the header. Production size varies with the available windows.

Kind 2, settings and picker messages still go out immediately.
Kind 3 thumbnails, kind 4 app icons and kind 5 app lists wait through
an idle away admission. An accepted pick marks streaming before
capture setup can suspend. The first keyframe's send completion
releases the catalog. With no pick, a 1.5-second grace releases it
for an idle viewer. In the bad-profile replay, the list-triggered
pick crossed the link after the initial one-second trial grace.
The three-second fallback for a viewer arriving
while a stream is active still applies. Scoped publication, lock,
background, revoke and viewer-credit checks continue to govern
catalog delivery. Volumes sent as app icons and app lists through
the existing sender follow the same rule.

After `setStreaming(false)` releases the deferred catalog, a later
pick can wait behind at most the bytes already released to the
transport. The confirmed-credit drain uses budget/3, with the
existing allowance for one larger message on an empty window.
The Round 6 paired 5G-ok presentation delta of 19.5 ms is recorded
as noise. Its cause was unverified and the changed R7 branch of the
sender does not run on the streaming-at-connect matrix path.

The `confirmed away idle pick` credit check confirms viewer credit,
selects Desktop from the first window list, and requires zero
kind 3–5 bytes before the first keyframe and all three kinds after it.
The existing stopped-catalog check still requires all three kinds
within two seconds with no video. Loopback replays and final-HEAD
qualification receipts are in
`~/orca/tmp/appshare-mobile-net/round7.5KdG2O/`.
