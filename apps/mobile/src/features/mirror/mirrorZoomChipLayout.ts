/**
 * Where the zoom chip may sit: the first free corner of the picture slot,
 * clear of the trackpad deck and a fold. The slot already excludes the rail,
 * bars and key row; no free corner means no chip for that layout.
 */

import { MIRROR_HINGE_CLEARANCE, type MirrorHinge, type MirrorRect } from "./mirrorLayout.ts";

/** The chip's planned box: a 44 pt target at least, wide for icon and factor. */
export const MIRROR_ZOOM_CHIP_SIZE = { width: 96, height: 48 } as const;

/** The chip keeps the notice band's 12 pt inset from the slot's edges. */
export const MIRROR_ZOOM_CHIP_INSET = 12;

/** The smallest target the chip may shrink to and still be a real button. */
const MIN_TARGET = 44;

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

export function deriveZoomChipRect(input: {
  readonly picture: MirrorRect;
  /** The physical fold, even while the split is off: never draw on the crease. */
  readonly hinge?: MirrorHinge | null;
  /** Drawn chrome the chip must not cover, e.g. the trackpad deck. */
  readonly avoid?: readonly MirrorRect[] | null;
  readonly size?: { readonly width: number; readonly height: number };
}): MirrorRect | null {
  const picture = input.picture;
  const width = Math.min(
    input.size?.width ?? MIRROR_ZOOM_CHIP_SIZE.width,
    picture.width - 2 * MIRROR_ZOOM_CHIP_INSET,
  );
  const height = Math.min(
    input.size?.height ?? MIRROR_ZOOM_CHIP_SIZE.height,
    picture.height - 2 * MIRROR_ZOOM_CHIP_INSET,
  );
  if (width < MIN_TARGET || height < MIN_TARGET) return null;
  const blocked: MirrorRect[] = [...(input.avoid ?? [])];
  if (input.hinge) {
    blocked.push({
      x: input.hinge.rect.x - MIRROR_HINGE_CLEARANCE,
      y: input.hinge.rect.y - MIRROR_HINGE_CLEARANCE,
      width: input.hinge.rect.width + 2 * MIRROR_HINGE_CLEARANCE,
      height: input.hinge.rect.height + 2 * MIRROR_HINGE_CLEARANCE,
    });
  }
  const left = picture.x + MIRROR_ZOOM_CHIP_INSET;
  const top = picture.y + MIRROR_ZOOM_CHIP_INSET;
  const right = picture.x + picture.width - MIRROR_ZOOM_CHIP_INSET - width;
  const bottom = picture.y + picture.height - MIRROR_ZOOM_CHIP_INSET - height;
  // Bottom left first: a Mac puts its menus, close buttons and status items at
  // the top, and Galaxy's Request control button sits at the bottom right.
  for (const corner of [
    { x: left, y: bottom },
    { x: right, y: top },
    { x: left, y: top },
    { x: right, y: bottom },
  ]) {
    const rect = { ...corner, width, height };
    if (!blocked.some((block) => intersects(rect, block))) return rect;
  }
  return null;
}
