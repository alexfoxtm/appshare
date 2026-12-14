/**
 * The Mirror zoom switch's base mode: Fit or Fill, never the momentary zoom.
 *
 * The switch has exactly two options and never none. Its subject is the base
 * scale of the drawing, not a pinch on top of it: Fill once the picture is
 * based on the cover (no letterbox band left), Fit while it is based on the
 * whole frame. A pinch magnifies on top of that base and must not move the
 * switch: from Fit it may pass the cover and still read Fit, and from Fill it
 * stays Fill.
 *
 * The scroll-view port reports the base itself: `isCover` is `base == .fill`
 * there, so between gestures a reading decides directly. `isFit` wins the tie
 * at zoom 1: the cover is at least 1, so Fill cannot draw anything different
 * there, and the Fill option is disabled.
 *
 * A native that only reports the momentary zoom (`isCover` is an equality
 * with the cover) would flip the switch on the first pinch. So once a pinch
 * has run, its readings are held until the person chooses a mode again: a
 * gesture never decides the base. The hold belongs to one picture; a new
 * share (a different picture, or no picture between shares) starts fresh.
 */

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
  /** The drawn picture's size; a different one is a different share. */
  readonly picture?: { readonly width: number; readonly height: number };
};

/** The switch's held choice: the base, and whether a pinch has run since it. */
export type ZoomSwitchState = {
  readonly mode: MirrorZoomMode;
  /** A pinch has run since the last choice: only a choice changes the mode now. */
  readonly held: boolean;
  /** The picture this state belongs to; a different one drops the hold. */
  readonly picture: string | null;
};

export const initialZoomSwitchState: ZoomSwitchState = { mode: "fit", held: false, picture: null };

function pictureKey(viewport: ZoomSwitchReading): string | null {
  const picture = viewport.picture;
  if (!picture || !(picture.width > 0) || !(picture.height > 0)) return null;
  return `${picture.width}x${picture.height}`;
}

/** Reads one viewport into the held state. Returns the same state when nothing moved. */
export function readZoomSwitch(
  state: ZoomSwitchState,
  viewport: ZoomSwitchReading,
): ZoomSwitchState {
  const picture = pictureKey(viewport);
  let next = state;
  if (picture === null) {
    // Between shares: the hold belonged to the picture that is gone.
    if (state.picture !== null || state.held) next = { ...state, held: false, picture: null };
  } else if (picture !== state.picture) {
    // A new picture is a new share: its base is not the old one's hold.
    next = { ...state, held: false, picture };
  }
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
