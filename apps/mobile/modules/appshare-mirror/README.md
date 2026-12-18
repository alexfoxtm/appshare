# `appshare-mirror`

One Expo module for the shared-window mirror: iPhone, iPad and Galaxy, one
contract. Swift on iPhone/iPad, Kotlin on Galaxy; the same TypeScript calls
both. Spec: `t3-mirror-spec/interface.md` (§n below refer to it).

## Rules the module holds

- **Zoom 1 is the whole picture, aspect-fitted.** Zoom never goes below 1.
- **A pinch goes through the cover up to five times the cover.**
  `maxZoom = 5 × coverZoom` on every device, for every share — read it, never
  compute it. A picture whose shape matches the pane still zooms in, to 5.
- **Fit returns to zoom 1, centred, in one tap**, and changes this device's
  drawing only. Fit shows whenever `pictureReady && zoom > 1` — no threshold.
- **A shared window starts at fit** whatever `startAt` says; the native side
  holds that rule. A full-screen share may start at cover, or with `auto` at
  cover only while the shapes are close: within 1.2 on the Galaxy, and within
  1.12 on iOS (the first frame and the re-choice after a fold). Fit returns
  both to zoom 1.
- **Nothing here resizes a Mac window.** Kind 9 carries `width`, `height`,
  `localCursor`, `fps` only — never `scale`, `fitSharedWindow` or
  `virtualDesktopCustom` — and goes out only when the pane, the wanted rate
  or the pointer flag changes. Never from zoom, pinch, pan or Fit. Kind 15
  is never sent. `WindowList.scopedViewport` is ignored.
- **The native side owns the pinch.** JavaScript hears the result.

## Layout

```
src/
  types.ts        §3 shapes: ConnectionState, Sources, ShareState, Viewport, MirrorError
  geometry.ts     pure §5 math + Viewport derivation (no platform, view or wire)
  viewport.ts     pure §4.4/§5.4/§5.5 view-state machine the natives mirror
  index.ts        AppShareMirror calls + <AppShareMirrorView>; getters for every event
  geometry.test.ts §8 vectors + the behaviour checks that are pure geometry
ios/
  MirrorGeometry.swift   §5 formulas
  MirrorPinch.swift      pinch arithmetic + two-finger classification + JS emission cadence (pure)
  MirrorTransport.swift  wire kinds (§7.1), kind-9 composer (§6), transport + decoder seams
  MirrorSession.swift    connection/share state machines, kind-9 sender, last-frame cache
  AppShareMirrorModule.swift  module definition: calls, events, view wiring, getters
  AppShareMirrorView.swift    pinch, Fit/setZoom/zoomBy/getViewport, mount delivery
android/                 the same contract in Kotlin (mirrors ios/ file for file)
```

## Tests

`tests/run-android.sh` runs the pure Kotlin sample-path suite offline
(`tests/android`, JDK + Gradle only, no device): geometry
vectors, pinch schedules, per-sample allocation bounds, transform change
gating and ownership, and the frame-time histogram. It also audits the view
source for the properties a JVM cannot run: the sample path never requests
layout, reaches
`setTransform` only through the change gate, and the panel-refresh request
stays local while kind 9 keeps the stream rate. When an Android SDK platform
jar is installed (no Android Gradle plugin, emulator or device), it also
compiles the live session sources against it and runs
`MirrorWindowShareMetadataTest`: a granted window's changed app or title
refreshes the published share without re-granting or resetting its picture.
Without the jar those session cases are skipped and the pure suite still
runs. Device evidence is captured
with [the pinch protocol](../../../../docs/operations/appshare-pinch-capture.md).

`tests/run-probes.sh` compiles and runs the Swift probe mains offline (macOS
with the Xcode command line tools, no simulator or device): each probe is
built with the production sources it exercises in a disposable directory,
runs with a fresh `TMPDIR`, and passes only on exit 0 with a PASS line. It
prints `PASS <name>`, or `SKIP <name> (<reason>)` only when this Mac has no
Mac Catalyst SDK. The three session probes (`MirrorLiveTransport`,
`MirrorOwnedLink`, `MirrorRouteOwner`) build as Mac Catalyst binaries against
the real session sources plus two minimal stubs in `tests/stubs/` for
`AppShareMirrorView` (ExpoModulesCore) and `HomeRouteGate` (AppShareNetwork);
the runner fails loudly when a stub declaration no longer matches the real
type.

```sh
tests/run-probes.sh                    # every probe
tests/run-probes.sh --list
tests/run-probes.sh --probe MirrorGeometry -v
tests/run-probes.sh --sources
```

`tests/bitrate-readback/` is the pure JS harness for the Low-vs-High quality
readback: native-shaped kind 16 payloads into a model of the session, the Mac's
answers back, and the target, running line, pin and pending value asserted after
each change at 60 and 120 fps and both capture scales. It proves the readback
model only; the visible sharpness proof needs the Galaxy. Run it with
`vp test run --project unit modules/appshare-mirror/tests/bitrate-readback` from
`apps/mobile`; its README has the vectors and what it models.

## Seams (round 3 state)

- **Transport** (`MirrorTransport`): the socket, hello-first, pairing store,
  Network peer list, window-list decoding and the kind 216-vs-6 choice land
  in a later round. The kinds are fixed here (§7.1); no second wire protocol.
  `connect` and every share call require the transport: with none, they
  reject instead of reporting a phantom connection. Each `connect` does all
  of its transport work as one turn on an ordered stream: a turn starts only
  after the previous turn finished, so at most one `open` is ever in flight,
  and a turn whose `open` succeeded after it lost the epoch closes the
  transport before the turn ends. The seam contract the session relies on:
  `open` returns or throws in bounded time, a throwing `open` leaves nothing
  active, and `close` is safe with nothing open and twice in a row.
- **Share completion**: a share request registers one waiter before the
  send, in the same critical section that opens the generation and admits
  it (admission holds only while the connected epoch is current). The first
  drawn frame completes that waiter and moves `ShareState` out of
  `starting`, emitted once. A stop, disconnect or replacement rejects the
  waiter; a send failure retires the failed generation to `none` through
  the observer — `ended` is never used for a share that never started —
  while a replacement keeps its waiter, callbacks and `starting`. Stale
  decoder callbacks are discarded by share generation, the view revalidates
  the frame id before applying, and teardown invalidates before any I/O.
- **HEVC decoder** (`MirrorFrameDecoder`): not in this repo. Round 3 ships
  `UnavailableFrameDecoder` — no picture, empty viewport, commands resolve
  against it — plus the `onPictureSizeChanged` path: a same-share resize
  applies §5.5 to the current zoom and pan and republishes the new share
  size with no readiness replay. When a decoder lands, `decode` feeds kinds
  0/1, `onFirstFrame` fires once per share, and an interrupted picture sends
  kind 44 (≤1/s) until the keyframe comes.
- **Input** (`MirrorInput`, kind 8): the host's `InputEvent` pointer and
  scroll cases, with positions and deltas normalized to frame fractions —
  down is `leftDown`, a drag is `move`, up is `leftUp`, a tap is down + up,
  a hold sends nothing new while the down stays held; a two-finger scroll
  is `scroll` with fractional location and natural-sign deltas, sent only
  when the stroke started on the frame. Touches that land on letterbox bars
  send nothing, and moves are clamped to the frame. An open press
  (`MirrorPress`) guarantees every down gets its up — including across a
  collapsed pane, where the cached fraction is released later. Round 3
  verified this encoding against the host decoder.
- **Sources UI data**: `getSources` returns an empty
  shape until the transport decodes the window list. The state machines,
  payloads and events are real.

## Mount delivery (§4.4, check 13)

The TypeScript mount reducer (`initialMirrorMount`, `attachMount`,
`layoutMount`) holds the native delivery order: a frame with a new id on a
drawable pane gives viewport then picture ready and records the id;
otherwise a pane change or a still-undelivered mount gives one viewport.
Each native layout pass consumes at most once: the mount emits the empty
viewport once; the first real layout with a cached frame emits one ready
viewport, then picture ready — with no new frame needed, guarded by the
frame id so a re-attach never replays, and a replacement frame that
arrives while the pane is zero is consumed by the next real layout instead
of skipped. The session keeps the
live share's first frame for this. Attaching before the first layout
applies nothing: a cover computed on a 0×0 pane would be 1, and the
fit-first rule would keep it. `getViewport()` agrees with the mounted
event; with no share the viewport is the empty one and there is no picture
event. Pinch moves coalesce to 30 Hz with a trailing delivery of the
latest state; classification and settle stay immediate.

## Later rounds

- Round 4: transport (TLS, hello 23, kinds 2/16/18 in, window-list decode,
  viewer-mode request 216 vs source 6, goodbye/reconnect mapping), pairing
  store, Network peers; HEVC decoder behind `MirrorFrameDecoder`, keyframe
  recovery; the Fit button (one RN component; label "Fit", touch target
  ≥44pt/48dp — text only, no copied glyph or icon); wire-capture checks 5–6.
