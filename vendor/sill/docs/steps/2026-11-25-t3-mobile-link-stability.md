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
