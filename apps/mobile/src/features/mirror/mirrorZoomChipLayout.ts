/**
 * Where a floating overlay may sit: the first free corner of the picture
 * slot, clear of the trackpad deck and a fold. The slot already excludes the
 * rail, bars and key row; no free corner means no overlay for that layout.
 */

import { MIRROR_HINGE_CLEARANCE, type MirrorHinge, type MirrorRect } from "./mirrorLayout.ts";

/** The chip's planned box: a 44 pt target at least, wide for icon and factor. */
export const MIRROR_ZOOM_CHIP_SIZE = { width: 96, height: 48 } as const;

/** The chip keeps the notice band's 12 pt inset from the slot's edges. */
export const MIRROR_ZOOM_CHIP_INSET = 12;

/** The smallest target the chip may shrink to and still be a real button. */
const MIN_TARGET = 44;

export type OverlayCorner = "top-left" | "top-right" | "bottom-left" | "bottom-right";

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

/**
 * The first corner box that fits the slot, clears the drawn chrome and the
 * fold, and still has room for its target. Order is the caller's priority.
 */
export function deriveOverlayRect(input: {
  readonly picture: MirrorRect;
  readonly size: { readonly width: number; readonly height: number };
  readonly corners: readonly OverlayCorner[];
  /** The physical fold, even while the split is off: never draw on the crease. */
  readonly hinge?: MirrorHinge | null;
  /** Drawn chrome the overlay must not cover, e.g. the trackpad deck. */
  readonly avoid?: readonly MirrorRect[] | null;
  readonly inset?: number;
  readonly minTarget?: number;
}): MirrorRect | null {
  const picture = input.picture;
  const inset = input.inset ?? MIRROR_ZOOM_CHIP_INSET;
  const minTarget = input.minTarget ?? MIN_TARGET;
  const width = Math.min(input.size.width, picture.width - 2 * inset);
  const height = Math.min(input.size.height, picture.height - 2 * inset);
  if (width < minTarget || height < minTarget || width <= 0 || height <= 0) return null;
  const blocked: MirrorRect[] = [...(input.avoid ?? [])];
  if (input.hinge) {
    blocked.push({
      x: input.hinge.rect.x - MIRROR_HINGE_CLEARANCE,
      y: input.hinge.rect.y - MIRROR_HINGE_CLEARANCE,
      width: input.hinge.rect.width + 2 * MIRROR_HINGE_CLEARANCE,
      height: input.hinge.rect.height + 2 * MIRROR_HINGE_CLEARANCE,
    });
  }
  const left = picture.x + inset;
  const top = picture.y + inset;
  const right = picture.x + picture.width - inset - width;
  const bottom = picture.y + picture.height - inset - height;
  for (const corner of input.corners) {
    const at =
      corner === "top-left"
        ? { x: left, y: top }
        : corner === "top-right"
          ? { x: right, y: top }
          : corner === "bottom-left"
            ? { x: left, y: bottom }
            : { x: right, y: bottom };
    const rect = { ...at, width, height };
    if (!blocked.some((block) => intersects(rect, block))) return rect;
  }
  return null;
}

export function deriveZoomChipRect(input: {
  readonly picture: MirrorRect;
  /** The physical fold, even while the split is off: never draw on the crease. */
  readonly hinge?: MirrorHinge | null;
  /** Drawn chrome the chip must not cover, e.g. the trackpad deck. */
  readonly avoid?: readonly MirrorRect[] | null;
  readonly size?: { readonly width: number; readonly height: number };
}): MirrorRect | null {
  // Bottom left first: a Mac puts its menus, close buttons and status items at
  // the top.
  return deriveOverlayRect({
    picture: input.picture,
    size: input.size ?? MIRROR_ZOOM_CHIP_SIZE,
    corners: ["bottom-left", "top-right", "top-left", "bottom-right"],
    ...(input.hinge !== undefined ? { hinge: input.hinge } : {}),
    ...(input.avoid !== undefined ? { avoid: input.avoid } : {}),
  });
}
