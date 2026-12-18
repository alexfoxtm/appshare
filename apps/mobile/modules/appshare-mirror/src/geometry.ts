/**
 * Pure zoom geometry for the shared-window mirror module (§5). No platform, view or wire
 * dependency: the Swift and Kotlin sides implement these formulas too. Sizes are layout
 * units (points/dp) except `picture`, in stream pixels (only its shape matters). Zoom is a
 * ratio against the aspect fit: zoom 1 is the whole picture fitted in the pane.
 */

import type { Point, Rect, Size, StartAt, Viewport } from "./types.ts";

/** Zoom 1 is the aspect fit and the floor. A pinch never goes below it. */
export const MIRROR_MIN_ZOOM = 1;
/** The ceiling is this many times the cover, on every device (§5.2, D1). */
export const MIRROR_MAGNIFY = 5;
/**
 * Pinch settle band (§5.4). Ends a pinch only; `fitAvailable` never uses it,
 * and starts, commands and resizes never settle.
 */
export const MIRROR_PINCH_SETTLE = 1.02;
/**
 * `startAt: "auto"` fills while the cover is at most this: about 5% cut from each side of one
 * axis. A larger cut would hide the Mac's menu bar or Dock, so the share starts at fit. The
 * iOS view's first frame and the re-chosen Fit or Fill after a fold read it; the Galaxy view
 * reads `MIRROR_AUTO_FILL_COVER`.
 */
export const MIRROR_AUTO_FILL_MAX_COVER = 1.12;
/**
 * `startAt: "auto"` fills when the cover crops at most a sixth of one axis: close shapes lose
 * a thin bar instead of showing one, and a far shape keeps the whole Mac in view. The Galaxy
 * (Android) view starts with this threshold.
 */
export const MIRROR_AUTO_FILL_COVER = 1.2;

function isPositiveFinite(value: number): boolean {
  return Number.isFinite(value) && value > 0;
}

/** False when a side is zero or not finite: nothing is drawn (§5.1). */
export function isDrawablePaneAndPicture(pane: Size, picture: Size): boolean {
  return (
    isPositiveFinite(pane.width) &&
    isPositiveFinite(pane.height) &&
    isPositiveFinite(picture.width) &&
    isPositiveFinite(picture.height)
  );
}

/** `fit` in §5.1: layout units per picture pixel at zoom 1. Zero when undrawable. */
export function fitScale(pane: Size, picture: Size): number {
  if (!isDrawablePaneAndPicture(pane, picture)) return 0;
  return Math.min(pane.width / picture.width, pane.height / picture.height);
}

/** The picture's drawn size at zoom 1, centred in the pane (§5.1). */
export function fittedSize(pane: Size, picture: Size): Size {
  const fit = fitScale(pane, picture);
  if (fit === 0) return { width: 0, height: 0 };
  return { width: picture.width * fit, height: picture.height * fit };
}

/**
 * The zoom at which the picture first covers the pane (§5.1). Always >= 1;
 * 1 when the pane or picture has a zero or non-finite side, or when their
 * shapes already match.
 */
/** Whether a screen share's first frame starts at the cover. */
export function startsFilled(startAt: StartAt, pane: Size, picture: Size): boolean {
  if (startAt === "auto") {
    return (
      isDrawablePaneAndPicture(pane, picture) &&
      coverZoomFor(pane, picture) <= MIRROR_AUTO_FILL_COVER
    );
  }
  return startAt === "cover";
}

export function coverZoomFor(pane: Size, picture: Size): number {
  if (!isDrawablePaneAndPicture(pane, picture)) return 1;
  const a = pane.width / picture.width;
  const d = pane.height / picture.height;
  const lo = Math.min(a, d);
  if (!isPositiveFinite(lo)) return 1;
  return Math.max(a, d) / lo;
}

/** Five times the cover (§5.2). Callers read `maxZoom`, never compute it. */
export function maxZoomFor(coverZoom: number): number {
  return coverZoom * MIRROR_MAGNIFY;
}

/**
 * Pan half-extents at `zoom` (§5.3). On an axis where the drawn picture is
 * smaller than the pane the limit is 0: the picture stays centred there, and
 * a pan never brings a bar in on an axis the picture covers.
 */
export function panLimits(pane: Size, fitted: Size, zoom: number): Point {
  return {
    x: Math.max(0, (fitted.width * zoom - pane.width) / 2),
    y: Math.max(0, (fitted.height * zoom - pane.height) / 2),
  };
}

export function clampPan(pan: Point, limits: Point): Point {
  return {
    x: Math.min(Math.max(pan.x, -limits.x), limits.x),
    y: Math.min(Math.max(pan.y, -limits.y), limits.y),
  };
}

export function clampZoom(zoom: number, maxZoom: number): number {
  if (!Number.isFinite(zoom)) return MIRROR_MIN_ZOOM;
  return Math.min(Math.max(zoom, MIRROR_MIN_ZOOM), maxZoom);
}

/**
 * One pinch step (§5.4). The fingers' midpoint moves `from` → `to` while
 * their spacing changes by `factor`. The point under the fingers stays under
 * them; the result is held to `1...maxZoom` and to the pan limits.
 */
export function pinchStep(args: {
  zoom: number;
  pan: Point;
  pane: Size;
  fitted: Size;
  maxZoom: number;
  from: Point;
  to: Point;
  factor: number;
}): { zoom: number; pan: Point } {
  const { pan, pane, fitted, maxZoom, from, to, factor } = args;
  const startZoom = args.zoom <= 0 || !Number.isFinite(args.zoom) ? MIRROR_MIN_ZOOM : args.zoom;
  const zoom = clampZoom(startZoom * factor, maxZoom);
  const ratio = zoom / startZoom;
  const cx = pane.width / 2;
  const cy = pane.height / 2;
  const raw = {
    x: to.x - cx - (from.x - cx - pan.x) * ratio,
    y: to.y - cy - (from.y - cy - pan.y) * ratio,
  };
  return { zoom, pan: clampPan(raw, panLimits(pane, fitted, zoom)) };
}

/**
 * Where a pinch comes to rest when the last finger lifts (§5.4). A zoom
 * below 1.02 settles to fit; otherwise a zoom inside 2% above the cover
 * settles to the cover. Anything else stays. The first rule wins when both
 * apply. Starts, commands and resizes never settle.
 */
export function settleZoom(zoom: number, coverZoom: number): number {
  if (zoom < MIRROR_PINCH_SETTLE) return MIRROR_MIN_ZOOM;
  if (zoom >= coverZoom && zoom < coverZoom * MIRROR_PINCH_SETTLE) return coverZoom;
  return zoom;
}

/**
 * The drawn picture rectangle in pane coordinates (§5.1): the fitted picture
 * at `zoom`, centred, moved by `pan`.
 */
export function pictureRect(args: { pane: Size; fitted: Size; zoom: number; pan: Point }): Rect {
  const { pane, fitted, zoom, pan } = args;
  const width = fitted.width * zoom;
  const height = fitted.height * zoom;
  return {
    x: (pane.width - width) / 2 + pan.x,
    y: (pane.height - height) / 2 + pan.y,
    width,
    height,
  };
}

/**
 * The same rectangle grown about its centre, keeping its shape, until it
 * covers `pane` on both axes. Fill draws through this: a pane that changed
 * under a stored zoom can never leave a band on one side. A rectangle that
 * already covers the pane (a pan included) is returned exactly.
 */
export function coveringRect(rect: Rect, pane: Size): Rect {
  const { width, height } = rect;
  if (!(width > 0) || !(height > 0) || !(pane.width > 0) || !(pane.height > 0)) return rect;
  const grow = Math.max(1, pane.width / width, pane.height / height);
  if (!Number.isFinite(grow) || grow <= 1) return rect;
  const grownWidth = width * grow;
  const grownHeight = height * grow;
  return {
    x: (pane.width - grownWidth) / 2,
    y: (pane.height - grownHeight) / 2,
    width: grownWidth,
    height: grownHeight,
  };
}

/**
 * Shown part of the picture as fractions, 0...1. At fit the whole picture
 * shows; zoomed in, the pan crops it.
 */
export function visibleFraction(args: {
  pane: Size;
  fitted: Size;
  zoom: number;
  pan: Point;
}): Rect {
  const { pane } = args;
  const { x: left, y: top, width: drawnWidth, height: drawnHeight } = pictureRect(args);
  if (!(drawnWidth > 0) || !(drawnHeight > 0)) return { x: 0, y: 0, width: 0, height: 0 };
  const shownLeft = Math.max(0, left);
  const shownTop = Math.max(0, top);
  const shownRight = Math.min(pane.width, left + drawnWidth);
  const shownBottom = Math.min(pane.height, top + drawnHeight);
  return {
    x: Math.min(1, Math.max(0, (shownLeft - left) / drawnWidth)),
    y: Math.min(1, Math.max(0, (shownTop - top) / drawnHeight)),
    width: Math.min(1, Math.max(0, (shownRight - shownLeft) / drawnWidth)),
    height: Math.min(1, Math.max(0, (shownBottom - shownTop) / drawnHeight)),
  };
}

/**
 * The point as fractions of the frame, **not clamped**. Nil when the drawn
 * size is not positive or the result is not finite. Fractions travel to the
 * host's `InputEvent`, which maps them onto the source itself.
 */
export function panePointToFrameFraction(args: {
  point: Point;
  pane: Size;
  picture: Size;
  zoom: number;
  pan: Point;
}): Point | null {
  const { point, pane, picture, zoom, pan } = args;
  const fitted = fittedSize(pane, picture);
  const drawnWidth = fitted.width * zoom;
  const drawnHeight = fitted.height * zoom;
  if (!(drawnWidth > 0) || !(drawnHeight > 0)) return null;
  const left = pane.width / 2 - drawnWidth / 2 + pan.x;
  const top = pane.height / 2 - drawnHeight / 2 + pan.y;
  const x = (point.x - left) / drawnWidth;
  const y = (point.y - top) / drawnHeight;
  if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
  return { x, y };
}

/** Both edges count as inside: `0 <= x <= 1 && 0 <= y <= 1`. */
export function isInsideFrame(fraction: Point): boolean {
  return fraction.x >= 0 && fraction.x <= 1 && fraction.y >= 0 && fraction.y <= 1;
}

/** Each axis held to `0...1`. */
export function clampToFrame(fraction: Point): Point {
  return {
    x: Math.min(1, Math.max(0, fraction.x)),
    y: Math.min(1, Math.max(0, fraction.y)),
  };
}

/**
 * A scroll event from two frame fractions: `x, y` is the clamped midpoint,
 * `dx, dy` is `to - from`, signed and not clamped (natural sign: the content
 * follows the fingers).
 */
export function frameScroll(
  from: Point,
  to: Point,
): { x: number; y: number; dx: number; dy: number } {
  const mid = clampToFrame({ x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 });
  return { x: mid.x, y: mid.y, dx: to.x - from.x, dy: to.y - from.y };
}

/**
 * Maps a touch in the pane back through the zoom and pan to the pixel under
 * the finger (§4.4). The caller converts nothing; every touch that goes to
 * the Mac is mapped here first. Within one pixel at any zoom.
 */
export function panePointToPicturePixel(args: {
  point: Point;
  pane: Size;
  fitted: Size;
  zoom: number;
  pan: Point;
  picture: Size;
}): Point {
  const { point, pane, fitted, zoom, pan, picture } = args;
  const drawnWidth = fitted.width * zoom;
  const drawnHeight = fitted.height * zoom;
  if (!(drawnWidth > 0) || !(drawnHeight > 0)) return { x: 0, y: 0 };
  const left = pane.width / 2 - drawnWidth / 2 + pan.x;
  const top = pane.height / 2 - drawnHeight / 2 + pan.y;
  return {
    x: ((point.x - left) / drawnWidth) * picture.width,
    y: ((point.y - top) / drawnHeight) * picture.height,
  };
}

/** The viewport with no picture drawn (§4.4). */
export function emptyViewport(): Viewport {
  return {
    pictureReady: false,
    zoom: 1,
    minZoom: 1,
    coverZoom: 1,
    maxZoom: MIRROR_MAGNIFY,
    canZoom: false,
    pan: { x: 0, y: 0 },
    pane: { width: 0, height: 0 },
    picture: { width: 0, height: 0 },
    fitted: { width: 0, height: 0 },
    visible: { x: 0, y: 0, width: 0, height: 0 },
    isFit: false,
    isCover: false,
    fitAvailable: false,
    gesture: "idle",
  };
}

/**
 * Derives the full viewport from the settled state. `zoom > 1` is exact: native stores
 * exactly 1 at fit, after a settle, after `fit()` and at a fit start, so `fitAvailable`
 * has no threshold. `isCover` is the base mode, not the cover equality: a pinch from Fit
 * can pass the cover and still read Fit.
 */
export function buildViewport(args: {
  pictureReady: boolean;
  pane: Size;
  picture: Size;
  base: "fit" | "fill";
  zoom: number;
  pan: Point;
  gesture: "idle" | "pinching";
}): Viewport {
  const { pictureReady, pane, picture, gesture } = args;
  if (!pictureReady || !isDrawablePaneAndPicture(pane, picture)) {
    return { ...emptyViewport(), pane };
  }
  const coverZoom = coverZoomFor(pane, picture);
  const maxZoom = maxZoomFor(coverZoom);
  const zoom = clampZoom(args.zoom, maxZoom);
  const fitted = fittedSize(pane, picture);
  const pan =
    zoom === MIRROR_MIN_ZOOM ? { x: 0, y: 0 } : clampPan(args.pan, panLimits(pane, fitted, zoom));
  return {
    pictureReady: true,
    zoom,
    minZoom: 1,
    coverZoom,
    maxZoom,
    canZoom: true,
    pan,
    pane,
    picture: { ...picture },
    fitted,
    visible: visibleFraction({ pane, fitted, zoom, pan }),
    isFit: zoom === MIRROR_MIN_ZOOM,
    isCover: args.base === "fill",
    fitAvailable: zoom > MIRROR_MIN_ZOOM,
    gesture,
  };
}
