/**
 * The minimap shown while the picture is cropped: the whole frame with the
 * part on screen marked. Pure geometry only, so the placement and the window
 * rectangle are testable without a renderer.
 */

import type { Rect, Size } from "../../../modules/appshare-mirror/src/types.ts";
import { MIRROR_HINGE_CLEARANCE, type MirrorHinge, type MirrorRect } from "./mirrorLayout.ts";

/** The largest box the map may take. A small picture keeps its own shape below it. */
export const MIRROR_CROP_MAP_MAX = { width: 68, height: 44 } as const;

/** The map keeps the notice band's 12 pt inset from the picture slot's edges. */
const MIRROR_CROP_MAP_INSET = 12;

/** A fraction this close to the whole frame is the whole frame, not a crop. */
const CROP_TOLERANCE = 0.002;

/** Whether any part of the picture is off screen. An empty viewport is not a crop. */
export function isPictureCropped(visible: Rect): boolean {
  if (!(visible.width > 0) || !(visible.height > 0)) return false;
  return visible.width < 1 - CROP_TOLERANCE || visible.height < 1 - CROP_TOLERANCE;
}

export type CropEdge = "left" | "right" | "top" | "bottom";

/**
 * The edges the pane hides, read from the shown fraction of the frame: the
 * viewport's offset is how much is cut on that side.
 */
export function cropHiddenEdges(visible: Rect): CropEdge[] {
  if (!isPictureCropped(visible)) return [];
  const edges: CropEdge[] = [];
  if (visible.x > CROP_TOLERANCE) edges.push("left");
  if (visible.x + visible.width < 1 - CROP_TOLERANCE) edges.push("right");
  if (visible.y > CROP_TOLERANCE) edges.push("top");
  if (visible.y + visible.height < 1 - CROP_TOLERANCE) edges.push("bottom");
  return edges;
}

/** How the crop map says the picture can be moved, or nothing when it cannot. */
export type CropMapHint = "drag" | "twoFingers" | null;

/**
 * The pan the crop map may promise. A trackpad lease owns the gesture on both
 * platforms, so it promises nothing there. Otherwise iOS Direct Touch pans
 * with one finger, and Android pans a zoomed picture with two.
 */
export function cropMapHint(input: {
  readonly platform: string;
  readonly inputMode?: "directTouch" | "touchpad";
}): CropMapHint {
  if (input.inputMode === "touchpad") return null;
  if (input.platform === "ios") return "drag";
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

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

/**
 * Where the map sits: the first free corner, starting top right so it stays
 * off the top-left handle and the bottom corners' controls. The slot already
 * clears the rail, bars and key row; the fold and drawn chrome are avoided
 * here.
 */
export function deriveCropMapRect(input: {
  readonly picture: MirrorRect;
  readonly size: Size;
  readonly hinge?: MirrorHinge | null;
  readonly avoid?: readonly MirrorRect[] | null;
}): MirrorRect | null {
  const { picture } = input;
  const width = Math.min(input.size.width, picture.width - 2 * MIRROR_CROP_MAP_INSET);
  const height = Math.min(input.size.height, picture.height - 2 * MIRROR_CROP_MAP_INSET);
  if (!(width > 0) || !(height > 0)) return null;
  const blocked: MirrorRect[] = [...(input.avoid ?? [])];
  if (input.hinge) {
    blocked.push({
      x: input.hinge.rect.x - MIRROR_HINGE_CLEARANCE,
      y: input.hinge.rect.y - MIRROR_HINGE_CLEARANCE,
      width: input.hinge.rect.width + 2 * MIRROR_HINGE_CLEARANCE,
      height: input.hinge.rect.height + 2 * MIRROR_HINGE_CLEARANCE,
    });
  }
  const left = picture.x + MIRROR_CROP_MAP_INSET;
  const top = picture.y + MIRROR_CROP_MAP_INSET;
  const right = picture.x + picture.width - MIRROR_CROP_MAP_INSET - width;
  const bottom = picture.y + picture.height - MIRROR_CROP_MAP_INSET - height;
  for (const corner of [
    { x: right, y: top },
    { x: right, y: bottom },
    { x: left, y: top },
    { x: left, y: bottom },
  ]) {
    const rect = { ...corner, width, height };
    if (!blocked.some((block) => intersects(rect, block))) return rect;
  }
  return null;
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
