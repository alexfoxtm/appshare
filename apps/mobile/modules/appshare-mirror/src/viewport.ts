/**
 * Pure view-state machine for the mirror view (§4.4, §5.4, §5.5).
 *
 * The native sides hold this same state next to the decoded picture: where a
 * share starts, what a command does, how a pinch settles, what a rotation or
 * a Mac-side resize keeps, and what a mounting view emits. Nothing here
 * touches the wire: `fit`, `setZoom` and `zoomBy` send nothing to the Mac
 * (§6), and a pane change sends the new pane size and nothing else.
 */

import {
  buildViewport,
  clampPan,
  clampToFrame,
  clampZoom,
  coverZoomFor,
  fittedSize,
  isDrawablePaneAndPicture,
  isInsideFrame,
  maxZoomFor,
  MIRROR_MIN_ZOOM,
  panLimits,
  pinchStep,
  settleZoom,
} from "./geometry.ts";
import type { Point, Size, StartAt, Viewport } from "./types.ts";

export type ShareTarget = "screen" | "window";

export type MirrorViewState = {
  pane: Size;
  /** Null until the first frame of the current share is drawn. */
  picture: Size | null;
  target: ShareTarget | null;
  startAt: StartAt;
  /**
   * The chosen base scale: Fill draws at the cover, Fit at the whole frame.
   * A pinch magnifies on top of it and never changes it.
   */
  base: "fit" | "fill";
  zoom: number;
  pan: Point;
  gesture: "idle" | "pinching";
  /**
   * The last drawable pane with its cover. A zero pane never forgets them:
   * when the pane becomes positive again the cover and the pan scale are
   * preserved the way section 5.5 says. Null until the first drawable pane.
   */
  lastDrawable: { pane: Size; cover: number } | null;
};

export function initialMirrorViewState(
  pane: Size,
  opts?: { startAt?: StartAt },
): MirrorViewState {
  return {
    pane: { ...pane },
    picture: null,
    target: null,
    startAt: opts?.startAt ?? "fit",
    base: "fit",
    zoom: MIRROR_MIN_ZOOM,
    pan: { x: 0, y: 0 },
    gesture: "idle",
    lastDrawable: null,
  };
}

function zoomRange(pane: Size, picture: Size): { coverZoom: number; maxZoom: number } {
  const coverZoom = coverZoomFor(pane, picture);
  return { coverZoom, maxZoom: maxZoomFor(coverZoom) };
}

/**
 * The base scale: the floor of the drawing. Fill is based on the cover, Fit on
 * the whole frame. A gesture magnifies on top of it, so the absolute zoom never
 * goes below it even while the gesture factor is below 1.
 */
function baseScaleOf(base: "fit" | "fill", pane: Size, picture: Size | null): number {
  if (picture === null) return MIRROR_MIN_ZOOM;
  return base === "fill" ? coverZoomFor(pane, picture) : MIRROR_MIN_ZOOM;
}

/**
 * The gesture factor a Fill base accepts: the scroll view's `zoomScale` floor
 * is 1, so a pinch cannot take the drawing under the cover. Clamping the
 * factor first keeps the anchor math at the accepted scale; clamping the
 * resulting zoom afterwards would commit the pan of the rejected one.
 */
function acceptedFactor(state: MirrorViewState, factor: number): number {
  if (state.picture === null || state.base === "fit") return factor;
  const floor = coverZoomFor(state.pane, state.picture);
  return Math.max(factor, floor / state.zoom);
}

/**
 * Holds a geometry-scaled zoom, and its pan, at the base floor. A pinch does
 * not use this: it clamps its factor first, so its pan is never the rejected
 * zoom's.
 */
function floorAtBase(
  base: "fit" | "fill",
  pane: Size,
  picture: Size | null,
  zoom: number,
  pan: Point,
): { zoom: number; pan: Point } {
  const floor = baseScaleOf(base, pane, picture);
  if (picture === null || zoom >= floor) return { zoom, pan };
  const fitted = fittedSize(pane, picture);
  return { zoom: floor, pan: clampPan(pan, panLimits(pane, fitted, floor)) };
}

/**
 * The first frame of a share (§4.4). A window share always starts at fit and
 * ignores `startAt`; a screen share starts at `startAt`. Read once here — a
 * rotation or a resize never applies it again (§5.5).
 */
export function applyFirstFrame(
  state: MirrorViewState,
  picture: Size,
  target: ShareTarget,
): MirrorViewState {
  const startFilled = target === "screen" && state.startAt !== "fit";
  const startZoom = startFilled ? coverZoomFor(state.pane, picture) : MIRROR_MIN_ZOOM;
  return {
    ...state,
    picture: { ...picture },
    target,
    base: startFilled ? "fill" : "fit",
    zoom: startZoom,
    pan: { x: 0, y: 0 },
    gesture: "idle",
    lastDrawable: isDrawablePaneAndPicture(state.pane, picture)
      ? { pane: { ...state.pane }, cover: coverZoomFor(state.pane, picture) }
      : state.lastDrawable,
  };
}

export function viewportOf(state: MirrorViewState): Viewport {
  if (state.picture === null) {
    const empty = buildViewport({
      pictureReady: false,
      pane: state.pane,
      picture: { width: 0, height: 0 },
      base: state.base,
      zoom: MIRROR_MIN_ZOOM,
      pan: { x: 0, y: 0 },
      gesture: state.gesture,
    });
    return { ...empty, gesture: state.gesture };
  }
  return buildViewport({
    pictureReady: true,
    pane: state.pane,
    picture: state.picture,
    base: state.base,
    zoom: state.zoom,
    pan: state.pan,
    gesture: state.gesture,
  });
}

/**
 * What a view that mounts onto this state emits, in order (§4.4, check 13):
 * `onViewportChange` once with the current state, then `onPictureReady` when
 * a frame of the current share is already drawn — with no new frame needed.
 * A view mounted with no share gets the empty viewport and no picture event.
 */
export function mountEvents(state: MirrorViewState): Array<"viewportChange" | "pictureReady"> {
  return state.picture === null ? ["viewportChange"] : ["viewportChange", "pictureReady"];
}

/** `fit()`: base Fit, zoom 1, pan zero. Changes this device's drawing only (§1.5). */
export function applyFit(state: MirrorViewState): MirrorViewState {
  if (state.picture === null) return state;
  return { ...state, base: "fit", zoom: MIRROR_MIN_ZOOM, pan: { x: 0, y: 0 }, gesture: "idle" };
}

/**
 * `fill()`: base Fill, zoom at the cover. Changes this device's drawing only.
 * The pan stays anchored at the pane centre, as the scroll-view port's Fill
 * does: a base change establishes a new reference, it does not recentre.
 */
export function applyFill(state: MirrorViewState): MirrorViewState {
  if (state.picture === null) return state;
  const { coverZoom, maxZoom } = zoomRange(state.pane, state.picture);
  const fitted = fittedSize(state.pane, state.picture);
  const at = { x: state.pane.width / 2, y: state.pane.height / 2 };
  const { pan } = pinchStep({
    zoom: state.zoom,
    pan: state.pan,
    pane: state.pane,
    fitted,
    maxZoom,
    from: at,
    to: at,
    factor: coverZoom / state.zoom,
  });
  return { ...state, base: "fill", zoom: coverZoom, pan, gesture: "idle" };
}

function setZoomIn(
  state: MirrorViewState,
  zoom: number,
  anchor?: Point,
): MirrorViewState {
  if (state.picture === null) throw mirrorNoPicture();
  const { maxZoom } = zoomRange(state.pane, state.picture);
  // The base is the floor: from Fill a command cannot go under the cover.
  const next = Math.max(clampZoom(zoom, maxZoom), baseScaleOf(state.base, state.pane, state.picture));
  if (next === MIRROR_MIN_ZOOM) return { ...state, zoom: next, pan: { x: 0, y: 0 } };
  const fitted = fittedSize(state.pane, state.picture);
  const cx = state.pane.width / 2;
  const cy = state.pane.height / 2;
  const at = anchor ?? { x: cx, y: cy };
  const ratio = next / state.zoom;
  // A set about an anchor is a pinch whose midpoint never moved (§5.4).
  const { pan } = pinchStep({
    zoom: state.zoom,
    pan: state.pan,
    pane: state.pane,
    fitted,
    maxZoom,
    from: at,
    to: at,
    factor: ratio,
  });
  return { ...state, zoom: next, pan };
}

/** `setZoom()`: held to `1...maxZoom`; rejects `noPicture` with no picture. */
export function applySetZoom(
  state: MirrorViewState,
  zoom: number,
  anchor?: Point,
): MirrorViewState {
  return setZoomIn(state, zoom, anchor);
}

/** `zoomBy()`: `setZoom(zoom * factor)`. The menu's Zoom In and Zoom Out. */
export function applyZoomBy(
  state: MirrorViewState,
  factor: number,
  anchor?: Point,
): MirrorViewState {
  if (state.picture === null) throw mirrorNoPicture();
  return setZoomIn(state, state.zoom * factor, anchor);
}

export function applyPinchBegin(state: MirrorViewState): MirrorViewState {
  if (state.picture === null) return state;
  return { ...state, gesture: "pinching" };
}

export function applyPinchStep(
  state: MirrorViewState,
  from: Point,
  to: Point,
  factor: number,
): MirrorViewState {
  if (state.picture === null) return state;
  const { maxZoom } = zoomRange(state.pane, state.picture);
  const fitted = fittedSize(state.pane, state.picture);
  const step = pinchStep({
    zoom: state.zoom,
    pan: state.pan,
    pane: state.pane,
    fitted,
    maxZoom,
    from,
    to,
    factor: acceptedFactor(state, factor),
  });
  return { ...state, zoom: step.zoom, pan: step.pan, gesture: "pinching" };
}

export type PinchStroke = { zoom: number; pan: Point };

/**
 * The last finger lifts (§5.4): settle the gesture factor to 1, or stay. The
 * absolute zoom is base × factor, so the settle never compares it with the
 * cover: a Fill base stays on its cover. Kept separate from
 * `applyPinchCancel`: three fingers put the zoom back where the stroke found it.
 */
export function applyPinchEnd(state: MirrorViewState): MirrorViewState {
  if (state.picture === null) return { ...state, gesture: "idle" };
  const base = baseScaleOf(state.base, state.pane, state.picture);
  const zoom = base * settleZoom(state.zoom / base, 1);
  if (zoom === MIRROR_MIN_ZOOM) {
    return { ...state, zoom, pan: { x: 0, y: 0 }, gesture: "idle" };
  }
  const fitted = fittedSize(state.pane, state.picture);
  return {
    ...state,
    zoom,
    pan: clampPan(state.pan, panLimits(state.pane, fitted, zoom)),
    gesture: "idle",
  };
}

export function applyPinchCancel(state: MirrorViewState, stroke: PinchStroke): MirrorViewState {
  if (state.picture === null) return { ...state, gesture: "idle" };
  return { ...state, zoom: stroke.zoom, pan: { ...stroke.pan }, gesture: "idle" };
}

/**
 * The pane or the picture changes: rotation, Split View, Stage Manager, a
 * fold, the keyboard, or a Mac-side window resize (§5.5). The scroll-view
 * port's order is kept: a view at zoom 1 stays fitted, a zoom sitting on the
 * old cover retargets to the new one whatever the base, and anything else
 * keeps its value, held to the new range. A Fill base is the floor, so the
 * result never drops under the new cover. The pan scales with the pane and is
 * held to the new limits.
 */
export function applyGeometryChange(
  state: MirrorViewState,
  next: { pane?: Size; picture?: Size },
): MirrorViewState {
  if (state.picture === null) {
    return next.pane ? { ...state, pane: { ...next.pane } } : state;
  }
  const oldPane = state.pane;
  const oldPicture = state.picture;
  const pane = next.pane ? { ...next.pane } : oldPane;
  const picture = next.picture ? { ...next.picture } : state.picture;
  if (!isDrawablePaneAndPicture(pane, picture)) {
    // No drawable pane or picture: keep the zoom and the remembered pane
    // untouched. The next positive layout resolves under §5.5.
    return { ...state, pane, picture };
  }
  const scalePane = oldPane.width > 0 && oldPane.height > 0
    ? oldPane
    : state.lastDrawable?.pane;
  // A collapsed old pane compares against the remembered cover, not a cover
  // computed on the zero pane — and the pan scales from the remembered pane.
  const oldCover = isDrawablePaneAndPicture(oldPane, oldPicture)
    ? coverZoomFor(oldPane, oldPicture)
    : (state.lastDrawable?.cover ?? null);
  const { coverZoom, maxZoom } = zoomRange(pane, picture);
  const lastDrawable: { pane: Size; cover: number } = { pane: { ...pane }, cover: coverZoom };
  const scaleX = scalePane && scalePane.width > 0 ? pane.width / scalePane.width : 1;
  const scaleY = scalePane && scalePane.height > 0 ? pane.height / scalePane.height : 1;
  const scaledPan = { x: state.pan.x * scaleX, y: state.pan.y * scaleY };
  const fitted = fittedSize(pane, picture);
  let zoom = clampZoom(state.zoom, maxZoom);
  let pan = clampPan(scaledPan, panLimits(pane, fitted, zoom));
  if (state.zoom === MIRROR_MIN_ZOOM) {
    zoom = MIRROR_MIN_ZOOM;
    pan = { x: 0, y: 0 };
  } else if (oldCover !== null && state.zoom === oldCover) {
    zoom = coverZoom;
    pan = clampPan(scaledPan, panLimits(pane, fitted, coverZoom));
  }
  const drawing = floorAtBase(state.base, pane, picture, zoom, pan);
  return { ...state, pane, picture, zoom: drawing.zoom, pan: drawing.pan, lastDrawable };
}

/**
 * Deferred attach (§4.4, check 13). A view that attaches before its first
 * real layout has a 0×0 pane: applying the cached frame then would compute
 * a cover of 1, and the first real layout would preserve that 1 by the
 * fit-first rule. Null while the pane has no drawable size — the caller
 * waits for real bounds and applies the frame there, so a cover start lands
 * on the cover, not at fit. After the first delivery the view takes every
 * frame as it arrives.
 */
export function applyAttachedFrame(
  state: MirrorViewState,
  picture: Size,
  target: ShareTarget,
): MirrorViewState | null {
  if (!isDrawablePaneAndPicture(state.pane, picture)) return null;
  return applyFirstFrame(state, picture, target);
}

export function mirrorNoPicture(): { code: "noPicture"; message: string } {
  return { code: "noPicture", message: "There is no picture to zoom." };
}

/**
 * An open press: one finger down whose `leftUp` has not been sent yet.
 * `fraction` is the last valid in-frame point and is non-nil exactly while
 * a down is unreleased. The views hold one and call these rules; the
 * release rule is the only place the press is cleared, so a down is never
 * left without its up — including across a collapsed pane.
 */
export type MirrorPress = { fraction: Point | null };

export function createMirrorPress(): MirrorPress {
  return { fraction: null };
}

export function pressIsDown(press: MirrorPress): boolean {
  return press.fraction !== null;
}

/** Already down, nil, or outside the frame: return nil, change nothing. */
export function pressBegin(press: MirrorPress, raw: Point | null): Point | null {
  if (press.fraction !== null || raw === null || !isInsideFrame(raw)) return null;
  press.fraction = { ...raw };
  return { ...raw };
}

/** Not down or nil: return nil, keep the cache. Else store and return the clamp. */
export function pressMove(press: MirrorPress, raw: Point | null): Point | null {
  if (press.fraction === null || raw === null) return null;
  const clamped = clampToFrame(raw);
  press.fraction = clamped;
  return { ...clamped };
}

/**
 * Not down: return nil. Else the clamped raw point, or the cached fraction
 * when raw is nil (the pane collapsed or the finger is gone). Clears.
 */
export function pressRelease(press: MirrorPress, raw: Point | null): Point | null {
  if (press.fraction === null) return null;
  const result = raw === null ? { ...press.fraction } : clampToFrame(raw);
  press.fraction = null;
  return result;
}

export type MirrorViewEvent =
  | { kind: "viewportChange"; viewport: Viewport }
  | { kind: "pictureReady"; picture: Size };
export type CachedFrame = { id: number; size: Size; target: ShareTarget };
export type MirrorMount = { view: MirrorViewState; didDeliverInitial: boolean; appliedFrameId: number };
export type MountStep = { mount: MirrorMount; events: MirrorViewEvent[] };

/** A mount before its first layout: 0×0 pane, nothing delivered, no frame applied. */
export function initialMirrorMount(opts?: { startAt?: StartAt }): MirrorMount {
  return {
    view: initialMirrorViewState({ width: 0, height: 0 }, opts),
    didDeliverInitial: false,
    appliedFrameId: -1,
  };
}

/**
 * One delivery decision in native order: a frame with a new id on a
 * drawable pane gives `[viewportChange, pictureReady]` and records the id;
 * otherwise `paneChanged || !didDeliverInitial` gives `[viewportChange]`;
 * otherwise `[]`.
 */
function deliverForLayout(
  mount: MirrorMount,
  frame: CachedFrame | null,
  paneChanged: boolean,
): MountStep {
  const { view, didDeliverInitial, appliedFrameId } = mount;
  if (
    frame !== null &&
    frame.id !== appliedFrameId &&
    isDrawablePaneAndPicture(view.pane, frame.size)
  ) {
    const next = applyFirstFrame(view, frame.size, frame.target);
    return {
      mount: { view: next, didDeliverInitial: true, appliedFrameId: frame.id },
      events: [
        { kind: "viewportChange", viewport: viewportOf(next) },
        { kind: "pictureReady", picture: { ...frame.size } },
      ],
    };
  }
  if (paneChanged || !didDeliverInitial) {
    return {
      mount: { ...mount, didDeliverInitial: true },
      events: [{ kind: "viewportChange", viewport: viewportOf(view) }],
    };
  }
  return { mount, events: [] };
}

/** Attaching delivers without a pane change. */
export function attachMount(mount: MirrorMount, frame: CachedFrame | null): MountStep {
  return deliverForLayout(mount, frame, false);
}

/**
 * A layout pass, mirroring the native `updatePane`: with an unchanged pane
 * it delivers with `false`; when the picture is null or the new pane is not
 * drawable it only stores the pane; otherwise it applies `applyGeometryChange`.
 * Then it delivers with `true`.
 */
export function layoutMount(mount: MirrorMount, pane: Size, frame: CachedFrame | null): MountStep {
  const samePane = mount.view.pane.width === pane.width && mount.view.pane.height === pane.height;
  if (samePane) return deliverForLayout(mount, frame, false);
  let view = mount.view;
  if (view.picture !== null && isDrawablePaneAndPicture(pane, view.picture)) {
    view = applyGeometryChange(view, { pane });
  } else {
    view = { ...view, pane: { ...pane } };
  }
  return deliverForLayout({ ...mount, view }, frame, true);
}
