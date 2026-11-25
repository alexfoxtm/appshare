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
