/**
 * The minimap shown while the picture is cropped: the whole frame with the
 * part on screen marked. Pure geometry only, so the placement and the window
 * rectangle are testable without a renderer.
 */

import type { Rect, Size } from "../../../modules/appshare-mirror/src/types.ts";
import { deriveOverlayRect } from "./mirrorZoomChipLayout.ts";
import type { MirrorHinge, MirrorRect } from "./mirrorLayout.ts";

/** The largest box the map may take. A small picture keeps its own shape below it. */
export const MIRROR_CROP_MAP_MAX = { width: 68, height: 44 } as const;

/** The map keeps the chip's inset from the picture slot's edges. */
const MIRROR_CROP_MAP_INSET = 12;

/** A fraction this close to the whole frame is the whole frame, not a crop. */
const CROP_TOLERANCE = 0.002;

/** Whether any part of the picture is off screen. An empty viewport is not a crop. */
export function isPictureCropped(visible: Rect): boolean {
  if (!(visible.width > 0) || !(visible.height > 0)) return false;
  return visible.width < 1 - CROP_TOLERANCE || visible.height < 1 - CROP_TOLERANCE;
}

/** How the crop map says the picture can be moved, or nothing when it cannot. */
export type CropMapHint = "drag" | "twoFingers" | null;

/**
 * The pan the crop map may promise. iOS Direct Touch pans with one finger;
 * Trackpad's first finger belongs to the Mac pointer, so it promises nothing.
 * Android pans a zoomed picture with two fingers.
 */
export function cropMapHint(input: {
  readonly platform: string;
  readonly inputMode?: "directTouch" | "touchpad";
}): CropMapHint {
  if (input.platform === "ios") return input.inputMode === "touchpad" ? null : "drag";
  return "twoFingers";
}

/** The map's box: the frame's shape fit inside the maximum. */
export function cropMapSize(picture: Size): Size {
  if (!(picture.width > 0) || !(picture.height > 0)) return { ...MIRROR_CROP_MAP_MAX };
  const scale = Math.min(
    MIRROR_CROP_MAP_MAX.width / picture.width,
    MIRROR_CROP_MAP_MAX.height / picture.height,
  );
  return { width: picture.width * scale, height: picture.height * scale };
}

/**
 * Where the map sits: the first free corner, starting top right so it stays
 * off the zoom chip's bottom left and the top-left handle.
 */
export function deriveCropMapRect(input: {
  readonly picture: MirrorRect;
  readonly size: Size;
  readonly hinge?: MirrorHinge | null;
  readonly avoid?: readonly MirrorRect[] | null;
}): MirrorRect | null {
  return deriveOverlayRect({
    picture: input.picture,
    size: input.size,
    inset: MIRROR_CROP_MAP_INSET,
    minTarget: 1,
    corners: ["top-right", "bottom-right", "top-left", "bottom-left"],
    ...(input.hinge !== undefined ? { hinge: input.hinge } : {}),
    ...(input.avoid !== undefined ? { avoid: input.avoid } : {}),
  });
}

/** The on-screen part as a rectangle inside the map. */
export function cropMapWindow(input: { readonly map: MirrorRect; readonly visible: Rect }): Rect {
  const { map, visible } = input;
  return {
    x: visible.x * map.width,
    y: visible.y * map.height,
    width: visible.width * map.width,
    height: visible.height * map.height,
  };
}
