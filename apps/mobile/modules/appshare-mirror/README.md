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
  holds that rule. A full-screen share may start at cover. Fit returns both
  to zoom 1.
- **Nothing here resizes a Mac window.** Kind 9 carries `width`, `height`,
  `localCursor`, `fps` only — never `scale`, `fitSharedWindow` or
  `virtualDesktopCustom` — and goes out only when the pane, the wanted rate
  or the pointer flag changes. Never from zoom, pinch, pan or Fit. Kind 15
  is never sent. `WindowList.scopedViewport` is ignored.
- **The native side owns the pinch.** JavaScript hears the result.

## Layout

```
src/
  types.ts        §3 shapes: Mac, ConnectionState, Sources, ShareState, Viewport, MirrorError
  geometry.ts     pure §5 math + Viewport derivation (no platform, view or wire)
  viewport.ts     pure §4.4/§5.4/§5.5 view-state machine the natives mirror
  index.ts        AppShareMirror calls + <AppShareMirrorView>; getters for every event
  geometry.test.ts §8 vectors + the behaviour checks that are pure geometry
ios/
  MirrorGeometry.swift   §5 formulas
  MirrorTransport.swift  wire kinds (§7.1), kind-9 composer (§6), transport + decoder seams
  MirrorSession.swift    connection/share state machines, kind-9 sender, last-frame cache
  AppShareMirrorModule.swift  module definition: calls, events, view wiring, getters
  AppShareMirrorView.swift    pinch, Fit/setZoom/zoomBy/getViewport, mount delivery
android/                 the same contract in Kotlin (mirrors ios/ file for file)
```

## Seams (round 2 state)

- **Transport** (`MirrorTransport`): the socket, hello-first, pairing store,
  Network peer list, window-list decoding and the kind 216-vs-6 choice land
  in round 3. The kinds are fixed here (§7.1); no second wire protocol.
  `connect` and every share call require the transport: with none, they
  reject instead of reporting a phantom connection.
- **Share completion**: a share request resolves on the first drawn frame of
  its share, which also moves `ShareState` out of `starting` (emitted once).
  A stop, disconnect or replacement share rejects the pending request; stale
  decoder callbacks are discarded by share generation, and the view
  revalidates the frame id before applying.
- **HEVC decoder** (`MirrorFrameDecoder`): not in this repo. Round 2 ships
  `UnavailableFrameDecoder` — no picture, empty viewport, commands resolve
  against it — plus the `onPictureSizeChanged` path: a same-share resize
  applies §5.5 to the current zoom and pan and republishes the new share
  size with no readiness replay. When a decoder lands, `decode` feeds kinds
  0/1, `onFirstFrame` fires once per share, and an interrupted picture sends
  kind 44 (≤1/s) until the keyframe comes.
- **Input** (`MirrorInput`, kind 8): down / drag / up (a tap is down + up),
  0.5 s hold, and scroll deltas in picture pixels — every position mapped
  back through the zoom and pan first. Round 3 binds the exact `InputEvent`
  keys when the transport decodes the live host list.
- **Discovery/sources UI data**: `getMacs`/`getSources` return empty
  shapes until the transport decodes the window list. The state machines,
  payloads and events are real.

## Mount delivery (§4.4, check 13)

The view emits `onViewportChange` once when it mounts onto real bounds. When
a frame of the current share is already drawn it then emits `onPictureReady`
— with no new frame needed, guarded by the frame id so a re-attach never
replays. The session keeps the live share's first frame for this. Attaching
before the first layout applies nothing: a cover computed on a 0×0 pane
would be 1, and the fit-first rule would keep it. `getViewport()` agrees
with the mounted event; with no share the viewport is the empty one and
there is no picture event.

## Later rounds

- Round 2: transport (TLS, hello 23, kinds 2/16/18 in, window-list decode,
  viewer-mode request 216 vs source 6, goodbye/reconnect mapping), pairing
  store, Network peers.
- Round 3: HEVC decoder behind `MirrorFrameDecoder`, keyframe recovery,
  the Fit button (one RN component; label "Fit", touch target ≥44pt/48dp —
  text only, no copied glyph or icon), wire-capture checks 5–6.
