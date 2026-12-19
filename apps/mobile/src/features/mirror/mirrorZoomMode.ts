/**
 * The Mirror zoom switch's base mode: Fit or Fill, never the momentary zoom, and never none.
 * Its subject is the base scale, not a pinch on top: Fill once based on the cover, Fit while
 * based on the whole frame; a pinch must not move it, so after one the readings are held
 * until the person chooses again. The hold belongs to one share and drops on an empty viewport.
 */

import { MIRROR_AUTO_FILL_MAX_COVER } from "../../../modules/appshare-mirror/src/geometry.ts";

export type MirrorZoomMode = "fit" | "fill";

/** The viewport fields the switch reads; a whole Viewport satisfies it. */
export type ZoomSwitchReading = {
  /** The momentary magnification; carried for context, never read as the base. */
  readonly zoom: number;
  /** The zoom at which the picture first covers the pane; never read as the base. */
  readonly coverZoom: number;
  readonly isFit: boolean;
  readonly isCover: boolean;
  readonly gesture?: "idle" | "pinching";
  /** False with no drawn picture, e.g. between shares. */
  readonly pictureReady?: boolean;
  /** The pane and the picture, when known: the Galaxy start rule shapes them. */
  readonly pane?: { readonly width: number; readonly height: number };
  readonly picture?: { readonly width: number; readonly height: number };
};

/** The switch's held choice: the base, and whether a pinch has run since it. */
export type ZoomSwitchState = {
  readonly mode: MirrorZoomMode;
  /** A pinch has run since the last choice: only a choice changes the mode now. */
  readonly held: boolean;
};

export const initialZoomSwitchState: ZoomSwitchState = { mode: "fit", held: false };

/** Reads one viewport into the held state. Returns the same state when nothing moved. */
export function readZoomSwitch(
  state: ZoomSwitchState,
  viewport: ZoomSwitchReading,
): ZoomSwitchState {
  // A picture that is gone is a share that ended: the hold goes with it.
  const next = viewport.pictureReady === false && state.held ? { ...state, held: false } : state;
  if (viewport.gesture === "pinching") {
    return next.held ? next : { ...next, held: true };
  }
  // Zoom 1 is Fit in every model: Fill cannot draw anything else there.
  if (viewport.isFit) return next.mode === "fit" ? next : { ...next, mode: "fit" };
  if (next.held) return next;
  if (viewport.isCover) return next.mode === "fill" ? next : { ...next, mode: "fill" };
  return next;
}

/** A person's choice from the switch: it replaces the held mode. */
export function chooseZoomSwitchMode(
  state: ZoomSwitchState,
  mode: MirrorZoomMode,
): ZoomSwitchState {
  return { ...state, mode, held: false };
}

/**
 * The Galaxy's side-crop cover limit, the same rule as the Kotlin view's
 * `AUTO_FILL_SIDE_COVER`: a pane taller than the picture crops only the Mac's
 * sides when filled, so the near-square inner screen may fill past the
 * sliver threshold instead of leaving black bands top and bottom.
 */
export const MIRROR_GALAXY_AUTO_FILL_SIDE_COVER = 2;

/** Whether filling this pane would crop only the picture's sides. */
function cropsSidesOnly(
  pane: { readonly width: number; readonly height: number } | undefined,
  picture: { readonly width: number; readonly height: number } | undefined,
): boolean {
  if (pane === undefined || picture === undefined) return false;
  if (!(pane.width > 0 && pane.height > 0 && picture.width > 0 && picture.height > 0)) return false;
  return pane.width * picture.height <= picture.width * pane.height;
}

/**
 * The base the `startAt: "auto"` rule picks for this pane: a window share fits, a screen share
 * fills while the cover crops little. A new display reads it again, because a Fill chosen on the
 * outer display can crop far more on the inner one. `galaxy` is the Android view, whose own
 * first-frame rule allows the side-only crop.
 */
export function autoStartMode(
  viewport: Pick<ZoomSwitchReading, "coverZoom" | "pane" | "picture">,
  windowShare: boolean,
  galaxy = false,
): MirrorZoomMode {
  if (windowShare) return "fit";
  if (
    galaxy &&
    cropsSidesOnly(viewport.pane, viewport.picture) &&
    viewport.coverZoom <= MIRROR_GALAXY_AUTO_FILL_SIDE_COVER
  ) {
    return "fill";
  }
  return viewport.coverZoom <= MIRROR_AUTO_FILL_MAX_COVER ? "fill" : "fit";
}

/**
 * The command that starts a share in this Mac's remembered mode, or null when there is nothing
 * remembered or the settled viewport already holds it. The mode is applied by the native Fit or
 * Fill command, so a restored Fill is the live cover of the current pane, never a stored scale.
 * A window share always fits, so a remembered Fill never crops one.
 */
export function rememberedZoomCommand(
  remembered: MirrorZoomMode | undefined,
  viewport: ZoomSwitchReading,
  windowShare: boolean,
): MirrorZoomMode | null {
  if (remembered === undefined) return null;
  if (remembered === "fill" && !windowShare) return viewport.isCover ? null : "fill";
  return viewport.isFit ? null : "fit";
}
