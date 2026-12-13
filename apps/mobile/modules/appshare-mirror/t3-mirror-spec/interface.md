# AppShare mirror module: the interface the mobile app calls

**Historical interface for host 317.** The geometry definitions and test vectors explain the references in [the mirror module](../README.md) and [its types](../src/types.ts). For current pairing, window selection, control and routing, use the native modules and [the Home build and verification guide](../../../../../docs/operations/appshare-mobile.md).

- **Caller:** the forked mobile app, one Expo and React Native codebase.
- **Module:** a local Expo module, `modules/appshare-mirror`, Swift on iPhone and iPad, Kotlin on Galaxy.
- **Host:** the current AppShare Mac host, `candidate-317` at `3ecc3976`. This contract needs no host change.
- **Read for this:** the fork design note; the host's viewport, stream-message, window-list, scoped-window-fit and scoped-share sources at `3ecc3976`; the iPhone and iPad zoom model (`StreamZoom`) and the Galaxy picture geometry (`PictureFill`) on the window-fit branch at `910af829`.

## 1. Rules the contract holds

1. **Zoom 1 is the whole picture, aspect-fitted in the pane.** Bars show only where the picture's shape and the pane's differ. Zoom never goes below 1.
2. **A pinch zooms in to the cover and then up to five times the cover.** The cover is `coverZoom`, the zoom at which the picture first covers the pane. The ceiling is `maxZoom = 5 × coverZoom` on every device and for every share. A picture whose shape matches the pane still zooms in, to 5.
3. **Fit returns to zoom 1, centred, in one tap.** It changes this device's drawing only. Fit is offered whenever the picture is not the centred fit, however small the difference.
4. **A shared window starts at fit. A full-screen share may start at cover.** Starting a screen at cover keeps the no-black-stripes behavior. Fit returns both to zoom 1.
5. **Nothing in this contract resizes or moves a Mac window.** No zoom, pinch, Fit, rotation or fold asks the Mac to resize (§6).
6. **The same TypeScript runs on all three devices.** A caller has no platform branch. Sizes are in layout units (points on iPhone and iPad, dp on Galaxy). Zoom is a ratio.
7. **The native side owns the pinch.** JavaScript is not in the gesture loop. It hears the result.

## 2. Shape

Two exports from `modules/appshare-mirror`:

- `AppShareMirror`: functions and events for Macs, the connection and what is shared.
- `<AppShareMirrorView>`: the native view that draws the picture and takes touches. It has props, events and three commands (`fit`, `setZoom`, `zoomBy`).

One connection at a time. One mirror view is attached to it at a time.

## 3. Types

```ts
type MacId = string;          // the Mac's stable AppShare id; never an address
type Size = { width: number; height: number };

type Mac = {
  id: MacId;
  name: string;               // a label, not an authorization
  paired: boolean;            // this device holds the Mac's pinned key
  online: boolean;
  routes: Array<'nearby' | 'network' | 'address'>;
  lastConnectedAt?: number;   // ms since 1970
};

type ConnectionState =
  | { phase: 'idle' }
  | { phase: 'connecting'; macId: MacId }
  | { phase: 'connected'; macId: MacId; macName: string; route: 'nearby' | 'network' | 'address' }
  | { phase: 'reconnecting'; macId: MacId; attempt: number }
  | { phase: 'closed'; macId: MacId; reason: CloseReason; message?: string; willRetry: boolean };

type CloseReason =
  | 'userDisconnected' | 'macQuit' | 'macSleeping' | 'macRestarting' | 'removed'
  | 'pairingRequired' | 'updateRequired' | 'busy' | 'networkLost' | 'refused' | 'timeout';

type Display = { id: string; name: string };

type WindowChoice = {
  id: string;                 // valid inside its offer only
  app: string;
  title: string;
  kind: 'window' | 'app' | 'reopen' | 'installed';
  appId?: string;             // groups one app's choices inside the offer
  detail?: string;            // "Minimized", "Hidden", "No open window", ...
  bundleId?: string;
};

type WindowOffer = {
  offerId: string;
  phase: 'available' | 'pending' | 'ready' | 'denied';
  catalog: 'running' | 'installed';
  choices: WindowChoice[];
  page: number;
  pageCount: number;
  note?: string;
};

type Sources = {
  screen: { offered: boolean; displays: Display[]; currentDisplayId?: string; canControl: boolean };
  window: { offered: boolean; offer?: WindowOffer };
  siblings: Array<{ windowId: number; app: string; title: string }>; // other windows of the shared app
  unavailable?: 'macLocked' | 'otherUserOnScreen';
};

type ShareState =
  | { phase: 'none' }
  | { phase: 'starting'; target: 'screen' | 'window' }
  | { phase: 'sharing'; target: 'screen'; displayId?: string; picture: Size }
  | { phase: 'sharing'; target: 'window'; app: string; title: string; picture: Size }
  | { phase: 'switching' }    // the Mac moves the grant to a newly picked window
  | { phase: 'ended'; reason: 'stopped' | 'windowClosed' | 'macLocked' | 'revoked' | 'connectionClosed' };

type Viewport = {
  pictureReady: boolean;      // a frame of the current share is drawn
  zoom: number;               // 1 ... maxZoom
  minZoom: 1;
  coverZoom: number;          // >= 1; the zoom at which the picture first covers the pane
  maxZoom: number;            // 5 * coverZoom (§5.2). Read it; never compute it
  canZoom: boolean;           // true whenever a picture is drawn; false only with no picture
  pan: { x: number; y: number };       // picture centre minus pane centre, layout units
  pane: Size;                 // the view's own bounds, layout units
  picture: Size;              // the stream's size in pixels; only its shape matters here
  fitted: Size;               // the picture at zoom 1, layout units
  visible: { x: number; y: number; width: number; height: number }; // shown part of the picture, 0...1
  isFit: boolean;             // pictureReady and zoom === 1; the pan is always zero at zoom 1
  isCover: boolean;           // pictureReady and zoom === coverZoom; true together with isFit when coverZoom is 1
  fitAvailable: boolean;      // pictureReady and zoom > 1: show the Fit button (§4.4)
  gesture: 'idle' | 'pinching';
};

type MirrorError = {
  code:
    | 'notConnected' | 'pairingRequired' | 'macOffline' | 'networkSignedOut' | 'updateRequired'
    | 'busy' | 'timeout' | 'cancelled' | 'notOffered' | 'offerExpired' | 'denied' | 'macLocked'
    | 'noPicture' | 'superseded';
  message: string;            // safe to show
};
```

## 4. Calls and events

Every call returns a Promise. A rejected Promise carries a `MirrorError`. Every event of the `AppShareMirror` module has a matching `get…()` that returns the current value, so a screen that mounts late never waits for an event. The view's state is read with `getViewport()` and is delivered once when the view mounts (§4.4).

### 4.1 Choose a Mac

| Call | Result | Notes |
|---|---|---|
| `AppShareMirror.startDiscovery()` | `void` | Starts nearby browsing and the AppShare Network peer list. Safe to call twice. |
| `AppShareMirror.stopDiscovery()` | `void` | Call when the chooser leaves the screen. |
| `AppShareMirror.getMacs()` | `Mac[]` | Saved Macs first, then found Macs, each Mac once. |

| Event | Payload | When |
|---|---|---|
| `onMacsChanged` | `{ macs: Mac[] }` | The list or any row's `online`, `paired` or `routes` changed. Whole list each time. |

A Mac found on two routes is one row. The module picks the route when it connects. The caller never sees an address.

### 4.2 Connect

| Call | Result | Notes |
|---|---|---|
| `AppShareMirror.connect(macId)` | `{ macId, macName }` | Resolves at `connected`. A second `connect` rejects the first with `superseded`. Rejects `pairingRequired` for an unpaired Mac. |
| `AppShareMirror.disconnect()` | `void` | Ends the session and stops automatic retry for that Mac. |
| `AppShareMirror.getConnectionState()` | `ConnectionState` | |

| Event | Payload | When |
|---|---|---|
| `onConnectionStateChanged` | `ConnectionState` | Every phase change. |

- The module reconnects by itself when the Mac says it may (sleep, restart, a route change). The caller sees `reconnecting`, then `connected`. A reconnect keeps the current zoom under §5.5; it does not reapply `startAt`.
- `closed` with `willRetry: false` is final until the caller calls `connect` again.
- `message`, when present, is the Mac's own line for the person and is shown as written.

### 4.3 Share a screen, share an app window

| Call | Result | Notes |
|---|---|---|
| `AppShareMirror.getSources()` | `Sources` | |
| `AppShareMirror.shareScreen({ displayId?, control? })` | `void` | Resolves when the first frame of the screen is drawn. No `displayId`: the Mac's current display. Rejects `notOffered` when `sources.screen.offered` is false. |
| `AppShareMirror.requestWindowChoices({ catalog?, query?, page? })` | `WindowOffer` | Asks the Mac for a fresh list, or a page or a filter of the live one. |
| `AppShareMirror.shareWindow({ offerId, choiceId })` | `void` | Resolves when the first frame of that window is drawn. Rejects `offerExpired` when the offer is no longer the live one. |
| `AppShareMirror.shareWindow({ windowId })` | `void` | Another window of the app already shared, from `sources.siblings`. |
| `AppShareMirror.stopSharing()` | `void` | The connection stays. |
| `AppShareMirror.getShareState()` | `ShareState` | |

| Event | Payload | When |
|---|---|---|
| `onSourcesChanged` | `Sources` | Displays, the offer, siblings or `unavailable` changed. |
| `onShareStateChanged` | `ShareState` | Every phase change, and when `picture` changes size. |

- Picking a window can make the Mac close the session and take the device back with the new grant. The module does that reconnect itself. The caller sees `switching`, then `sharing`. `onConnectionStateChanged` does not report it as a drop.
- A shared window starts at zoom 1. A screen share starts at zoom 1 or at `coverZoom`, as the view's `startAt` says (§4.4).
- `sharing.picture` is the stream's pixel size. A window the person resizes on the Mac changes it, and the view recomputes its range (§5.5).

### 4.4 The view: pinch zoom, Fit, the aspect-fit minimum

```tsx
<AppShareMirrorView
  style={...}                 // its bounds are the pane
  startAt="fit"               // 'fit' | 'cover'; where a screen share starts. Default 'fit'.
                              // A window share always starts at fit and ignores 'cover'
  pinchEnabled                // default true
  onViewportChange={(e) => ...}   // e.nativeEvent: Viewport
  onPictureReady={(e) => ...}     // first frame drawn; e.nativeEvent: { picture: Size }
/>
```

Commands on the view's ref. Each returns a Promise:

| Command | Result | Effect |
|---|---|---|
| `getViewport()` | `Viewport` | The current viewport. Changes nothing. Never rejects while the view is mounted. |
| `fit({ animated? })` | `Viewport` | Zoom 1, pan zero. `animated` defaults to true. Sends nothing to the Mac. With no picture it changes nothing and resolves. |
| `setZoom(zoom, { anchor?, animated? })` | `Viewport` | Zoom held to `1...maxZoom`. `anchor` is a pane point that stays still; default the pane's centre. Rejects `noPicture` with no picture. |
| `zoomBy(factor, { anchor?, animated? })` | `Viewport` | `setZoom(zoom * factor)`. For the menu's Zoom In and Zoom Out. Rejects `noPicture` with no picture. |

**Reading the view's state.** There are two ways, and they agree:

- `getViewport()` returns the current `Viewport` at any time. `pictureReady` in it is the readiness.
- When the view mounts, it emits `onViewportChange` once with the current `Viewport`. If a frame of the current share is already drawn, it then emits `onPictureReady`. A view that mounts onto a running share therefore gets both without waiting for a new frame.

With no picture drawn the viewport is the empty one: `pictureReady: false`, `zoom: 1`, `coverZoom: 1`, `maxZoom: 5`, `canZoom: false`, `pan` zero, `picture` and `fitted` 0×0, `visible` all zeros, `isFit`, `isCover` and `fitAvailable` false, `gesture: 'idle'`.

`onPictureReady` fires on the first drawn frame of each share, and once at mount as above. It fires again after `switching`, for the new window.

`onViewportChange` fires:

- once when the view mounts, with the current state;
- once when a pinch begins (`gesture: 'pinching'`) and once when it ends (`gesture: 'idle'`, after the settle of §5.4);
- during a pinch, at most 30 times a second;
- after any command but `getViewport`, after the pane or the picture changes size, and when `pictureReady` changes.

**The Fit button** is one React Native component for all three devices. It shows while `fitAvailable` is true and calls `fit()`.

`fitAvailable` is true for every viewport that is not the centred fit: `pictureReady && zoom > 1`. The pan limits at zoom 1 are zero on both axes (§5.3), so `zoom > 1` covers every moved picture too. There is no threshold in it. A screen share that starts at a cover of 1.01 is cropped by a few pixels, and Fit shows for it.

The 1.02 of §5.4 is a different thing. It decides where a pinch comes to rest when the fingers lift. It never decides whether Fit shows. The native side stores exactly 1 at fit, after a settle, after `fit()` and at a fit start, so `zoom > 1` is an exact comparison.

The button's label is "Fit". Its accessibility label is "Fit window" for a window and "Fit screen" for a screen, with the hint "Shows the whole picture". Its touch target is at least 44 points or 48 dp. It uses AppShare's own glyph and type. The session menu's Fit Window calls the same `fit()`.

**Touches.** One finger is the Mac's: tap, hold, drag. Two fingers are a pinch when their spacing changes more than their midpoint moves, and the Mac's scroll otherwise. The native side decides once per stroke and keeps the answer until the last finger lifts. Every touch that goes to the Mac is first mapped back through the zoom and pan, so it lands on the pixel under the finger at any zoom. The caller converts nothing.

`startAt` applies only to a share started by `shareScreen` or `shareWindow`. It is the person's saved Fit or Fill, where Fill is `'cover'`, and Fill is what keeps a full-screen share free of black stripes. A window share starts at fit whatever the prop says; the native side holds that rule, so no caller can start a window cropped. `startAt` is read once, when a share's first frame is drawn. It does not apply again on a reconnect, a change of the shared display's size, a rotation or a resize, which keep the current zoom under §5.5. A new `shareScreen` call, including one that picks another `displayId`, is a new share and reads `startAt` once. Fit and Fill are two zoom values of one model and not two modes. `fit()` returns either share to zoom 1.

## 5. The zoom model

This section is normative. Both native sides implement these formulas, and the test vectors in §8 hold on all three devices.

### 5.1 Fit and cover

Pane `(pw, ph)` in layout units. Picture `(vw, vh)` in pixels.

```
a = pw / vw          d = ph / vh
fit       = min(a, d)
fitted    = (vw * fit, vh * fit)          // drawn size at zoom 1, centred
coverZoom = max(a, d) / min(a, d)         // >= 1
drawn(z)  = fitted * z                    // centred, then moved by pan
```

A pane or picture with a side of zero or a value that is not finite gives `coverZoom = 1` and draws nothing.

### 5.2 Range

```
minZoom = 1
magnify = 5
maxZoom = coverZoom * magnify             // five times the cover
canZoom = a picture is drawn
```

`magnify` is 5 on all three devices (decision D1, settled, §9). The pinch is not capped at the cover: it passes `coverZoom` and stops at `maxZoom`. A caller reads `maxZoom` from the event and never computes it.

When the picture's shape is the pane's, `coverZoom` is 1 and `maxZoom` is 5. Fit and cover are then the same drawing, and a pinch still zooms in to five times it.

### 5.3 Pan

```
limitX = max(0, (fitted.width  * z - pw) / 2)
limitY = max(0, (fitted.height * z - ph) / 2)
pan.x in [-limitX, +limitX]     pan.y in [-limitY, +limitY]
```

On an axis where the drawn picture is smaller than the pane the limit is 0, so the picture stays centred there. A pan never brings a bar in on an axis the picture covers.

### 5.4 Pinch and settle

One step of a pinch, with the fingers' midpoint moving from `from` to `to` and their spacing changing by `factor`:

```
z1    = clamp(z0 * factor, 1, maxZoom)
c     = (pw / 2, ph / 2)
pan1  = (to - c) - (from - c - pan0) * (z1 / z0)      // the point under the fingers stays under them
pan1  = clamp(pan1, limits(z1))
```

When the last finger lifts:

- `z < 1.02` settles to zoom 1 with pan zero;
- otherwise `coverZoom <= z < coverZoom * 1.02` settles to `coverZoom`, with the pan held to its limits.

The first rule wins when both apply. These thresholds act only when a pinch ends. A viewport that is set by a start, a command or a resize is never settled, and `fitAvailable` does not use them (§4.4).

Three fingers on the picture cancel the pinch and put the zoom back where the stroke found it.

### 5.5 When the pane or the picture changes

The pane changes on rotation, Split View, Stage Manager, a fold or unfold, and when the keyboard or a panel takes room. The picture changes when the Mac window is resized on the Mac or the shared display's size changes.

1. Recompute `fit`, `coverZoom` and `maxZoom`.
2. **Fit first.** A view whose zoom was 1 stays at zoom 1, pan zero. This rule is tested before the next one.
3. **Cover only from above fit.** A view whose zoom was above 1 and equal to the old `coverZoom` moves to the new `coverZoom`, pan scaled and held to the new limits.
4. Any other zoom keeps its value, held to the new range. The pan scales with the pane and is held to the new limits.
5. Emit `onViewportChange`.

Rule 2 comes first because of matching shapes. When the picture's shape is the pane's, `coverZoom` is 1, and zoom 1 is both the fit and the cover. That viewport counts as fitted. After a rotation that makes the shapes differ it stays at zoom 1, the whole picture with bars, and does not jump to the new cover. This holds for a screen share that was started with `startAt="cover"` as well.

A pane change sends the Mac its new size and nothing else (§6). A fitted window is still fitted after the device turns.

## 6. Fit does not resize the Mac window

The host resizes a shared window only from a kind 9 `Viewport` that carries `fitSharedWindow: true`, or a `scale`. The module sends neither.

| Rule | Detail |
|---|---|
| Kind 9 carries | `width`, `height` (the pane), `localCursor`, `fps`. |
| Kind 9 never carries | `scale`, `fitSharedWindow`, `virtualDesktopCustom`. The keys are left out of the JSON. |
| Kind 9 goes out | when the pane changes size, when the wanted frame rate changes, when the local pointer flag changes. |
| Kind 9 never goes out | from `fit`, `setZoom`, `zoomBy`, a pinch or a pan. |
| Kind 15 `windowCommand` | never sent by this contract. |
| `WindowList.scopedViewport: 1` | ignored. The module does not opt in. |

At `3ecc3976` the host's `ScopedWindowFit.size` already answers nil for every viewport, so the window stays the size its owner left it. The module does not lean on that. It holds the rule itself, so a later host cannot bring the resize back.

## 7. What each side maps to

### 7.1 Host messages (kinds from `StreamMessage.swift`)

| Call | Wire |
|---|---|
| `connect` | AppShare TLS to the Mac's pinned key, then kind 23 `hello` first. Kind 2 `windowList`, 16 and 18 follow. Embedded route: `dial` in `network/CONTRACT.md`. |
| `disconnect` | Close. Kind 22 `goodbye` from the Mac maps to `CloseReason` and `willRetry` (`reconnect`). |
| `getSources` | From kind 2: `viewerModes.mirror.displays` and `display`, `windowPicker`, `windows`, `locked`, `offConsole`. |
| `shareScreen` | Kind 216 `ViewerModeRequest { generation, mode: "mirror", display, control }` when `viewerModes.offered` has `mirror`. A Mac with no `viewerModes`: kind 6 `StreamSource.desktop`. |
| `requestWindowChoices` | Kind 202 `{ action: "request", page?, offer?, query?, allApps? }`. The answer is `WindowList.windowPicker`. |
| `shareWindow({ offerId, choiceId })` | Kind 202 `{ action: "choose", offer, id }`. The Mac may answer with goodbye `windowSwitch`; the module reconnects once to the same Mac. |
| `shareWindow({ windowId })` | Kind 6 `StreamSource.window(id)` stamped with `scopedWindowSwitch` from the list. |
| `stopSharing` | Kind 6 `StreamSource.none` where the Mac lets the viewer choose; otherwise the module stops drawing and reports `ended`. |
| first frame, recovery | Kinds 0 and 1 in; kind 44 `keyframeRequest` out when the picture was interrupted. |

### 7.2 iPhone and iPad (Swift, from `StreamZoom` at `910af829`)

The branch measures a window's scale against its cover: 1 is the cover and the floor is `windowFitScale`, below 1. The contract measures against the fit. The module converts at its edge:

```
contract zoom = StreamZoom.scale / windowFitScale(window, pane)
coverZoom     = 1 / windowFitScale(window, pane)
```

Changes the module needs against the branch:

- a new window share starts at the floor (`fitWindow`), not at 1× cover (`reset`);
- a screen share uses the same model, with Fit as zoom 1 and Fill as `coverZoom`, and its ceiling is five times the cover in both. On the branch a screen in Fit stops at five times the fit;
- the Fit chip drawn in `StreamScreen` goes away; the JavaScript button replaces it;
- `fitAvailable` is `zoom > 1` with no threshold. The branch's `cropsWindow` waits for 1.02 times the floor, which hides Fit for a picture cropped by less than 2%;
- a pane change tests fit before cover (§5.5), so a view at zoom 1 with matching shapes stays fitted after a turn.

A window's ceiling needs no change: the branch's `ceiling(in:)` is five times its 1× cover, which is the contract's `maxZoom`. `fitWindow` is the contract's `fit`. It sends no viewport, as on the branch.

### 7.3 Galaxy (Kotlin, from `PictureFill` at `910af829`)

`PictureFill` already measures zoom against `base`, and `windowShareScale = FIT` makes zoom 1 the aspect fit. `fitted` and `coverZoom` are the formulas of §5.1 as written.

Changes the module needs against the branch:

- `clampZoom` takes its ceiling from `5 × coverZoom`. Its fixed `MAX_ZOOM = 5` is five times the fit, which stops short of the contract's ceiling wherever the shapes differ;
- a screen share uses `FIT` as its base too, and starts at `coverZoom` when `startAt` is `'cover'`;
- the Galaxy Fit button the branch left undrawn is not needed in `StreamView.kt`; the JavaScript button covers it;
- the module reports `fitAvailable` as `zoom > 1` with no threshold, and on a pane change tests fit before cover (§5.5), the same as iPhone and iPad.

On the branch the two platforms disagree on a shared window's ceiling: five times the cover on iPhone and iPad, five times the fit on Galaxy. The contract gives all three devices five times the cover, for a window and for a screen.

## 8. Test vectors

`coverZoom`, `maxZoom` and the pan limits at cover, from §5. Sizes in layout units; pictures in pixels.

| Case | Pane | Picture | Fitted at zoom 1 | coverZoom | maxZoom | Pan limits at cover (x, y) |
|---|---|---|---|---|---|---|
| iPhone portrait | 393×660 | 1440×900 | 393.0×245.6 | 2.6870 | 13.4351 | ±331.5, 0 |
| iPhone landscape | 760×340 | 1440×900 | 544.0×340.0 | 1.3971 | 6.9853 | 0, ±67.5 |
| iPad landscape | 1376×944 | 1440×900 | 1376.0×860.0 | 1.0977 | 5.4884 | ±67.2, 0 |
| iPad, same shape | 1376×944 | 1376×944 | 1376.0×944.0 | 1.0000 | 5.0000 | 0, 0 |
| Galaxy Fold inner | 752×800 | 1440×900 | 752.0×470.0 | 1.7021 | 8.5106 | ±264.0, 0 |
| Galaxy Fold cover | 360×650 | 1440×900 | 360.0×225.0 | 2.8889 | 14.4444 | ±340.0, 0 |
| iPhone portrait, tall window | 393×660 | 600×1300 | 304.6×660.0 | 1.2902 | 6.4508 | 0, ±95.8 |
| iPad landscape, 16:10 screen | 1376×944 | 3024×1964 | 1376.0×893.7 | 1.0563 | 5.2816 | ±38.7, 0 |
| Near-square screen | 1000×1000 | 1010×1000 | 1000.0×990.1 | 1.0100 | 5.0500 | ±5.0, 0 |

Pinch vector: pane 393×660, picture 1440×900, zoom 1, pan zero. A pinch of factor 2 with the midpoint held at (100, 200) gives zoom 2 and pan (96.5, 0). The raw pan is (96.5, 130); the y limit at zoom 2 is 0.

Same-shape vector: pane and picture 1376×944, zoom 1. `setZoom(2)` about the pane's centre gives zoom 2, pan zero and pan limits (±688, ±472). `setZoom(9)` gives zoom 5.

Near-cover vector: "Near-square screen" as a screen share with `startAt="cover"`. The first frame reports `zoom: 1.01`, `pan: (0, 0)`, `isCover: true`, `isFit: false`, `fitAvailable: true`. Five layout units are cropped at the left and at the right. `fit()` then gives `zoom: 1`, `isFit: true`, `fitAvailable: false`.

Behaviour checks, the same on each device. A pinch is given by its scale factor, the fingers' spacing now over their spacing when they landed:

1. A new window share reports `zoom: 1`, `isFit: true`, `fitAvailable: false`.
2. At zoom 1, two fingers moved together (spacing shrinks, factor below 1, for example 0.5) leave `zoom: 1` and `pan: (0, 0)`.
3. From zoom 1, two fingers moved apart (spacing grows, factor above 1) raise the zoom through `coverZoom` without stopping there, up to `maxZoom`, which equals `5 × coverZoom` on every device. A factor of `coverZoom` gives `isCover: true`. Any factor of `5 × coverZoom` or more gives `zoom: maxZoom`.
4. `fit()` from any zoom and pan gives `zoom: 1`, `pan: (0, 0)`.
5. From first frame to `fit()` returning, a wire capture shows no kind 9 with `scale` or `fitSharedWindow`, no kind 15, and no outbound message caused by `fit()`.
6. The Mac window's frame, read on the Mac before and after ten pinches, a rotation and a `fit()`, is unchanged.
7. Rotation, three starting cases:
   - at fit with different shapes (`zoom: 1`): still `zoom: 1`, `isFit: true`;
   - at cover above fit (`zoom === coverZoom > 1`): `zoom` is the new `coverZoom`, `isCover: true`;
   - at matching shapes, where zoom 1 is both fit and cover (`isFit` and `isCover` both true), turned so the shapes differ: `zoom: 1`, `isFit: true`, `isCover: false`, `fitAvailable: false`. The same result for a screen share that was started with `startAt="cover"`.
8. A tap at any zoom reaches the Mac at the pixel under the finger, within one pixel.
9. "iPad, same shape": `canZoom` is true and fingers moved apart reach zoom 5. The Fit button shows at every zoom above 1. A pinch that ends below 1.02 settles to 1 and the button hides. `fit()` returns to zoom 1.
10. A window share mounted with `startAt="cover"` still reports `zoom: 1` on its first frame. A screen share mounted with `startAt="cover"` reports `zoom: coverZoom` and `isCover: true`, with no bar on any edge.
11. `fit()` on a screen share that started at cover gives `zoom: 1`, and the Mac's display and windows are unchanged.
12. The near-cover vector above: Fit shows on the first frame, and one tap returns to fit.
13. A view mounted onto a share that is already drawing gets `onViewportChange` with `pictureReady: true` and then `onPictureReady`, with no new frame needed. `getViewport()` returns the same viewport. A view mounted with no share gets the empty viewport and no `onPictureReady`.

## 9. Settled decisions

Both were settled in round 2. Neither is open.

- **D1. Magnification is kept. `magnify` is 5.** The minimum is the aspect fit, zoom 1. A pinch zooms in to the cover and then up to five times that cover, on every device and for every share. The pinch is not capped at the cover. On the window-fit branch only a shared window on iPhone and iPad, and a screen in Fill there, already have this ceiling; a screen in Fit on those devices and a shared window on Galaxy stop at five times the fit and move to it (§7.2, §7.3). A picture whose shape matches the pane still zooms in. Stated in §1 rule 2 and §5.2.
- **D2. A shared window starts at fit. A full-screen share may start at cover.** Starting a screen at cover keeps the existing no-black-stripes behavior. Fit returns both to zoom 1, the whole picture aspect-fitted, and does not resize the Mac. Stated in §1 rules 3 to 5, §4.4 and §6.

iPhone, iPad and Galaxy use this one contract.

## 10. Not in this contract

Pairing and the pairing code, AppShare Network sign-in, the keyboard and key rows, the trackpad panel, the Mac's menus and Dock, sound and microphone, clipboard, files, recording, picture in picture, the Mac's own pinch and rotate, the terminal panel, the Virtual Desktop and the Duo posture. Each belongs to its own lane and must leave §1 and §6 intact.
