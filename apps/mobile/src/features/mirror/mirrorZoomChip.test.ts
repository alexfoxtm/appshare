/**
 * Vectors for `deriveZoomChipRect`: the chip keeps to the picture slot, starts
 * bottom left, steps around drawn chrome and a fold, and gives up when no
 * corner is free.
 */

import { describe, expect, test } from "vite-plus/test";

import { MIRROR_HINGE_CLEARANCE, type MirrorRect } from "./mirrorLayout.ts";
import {
  deriveZoomChipRect,
  MIRROR_ZOOM_CHIP_INSET,
  MIRROR_ZOOM_CHIP_SIZE,
} from "./mirrorZoomChipLayout.ts";

const picture: MirrorRect = { x: 0, y: 100, width: 400, height: 300 };

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

describe("deriveZoomChipRect", () => {
  test("a free slot puts the chip bottom left, off the Mac's menus and close buttons", () => {
    expect(deriveZoomChipRect({ picture })).toEqual({
      x: picture.x + MIRROR_ZOOM_CHIP_INSET,
      y:
        picture.y + picture.height - MIRROR_ZOOM_CHIP_INSET - MIRROR_ZOOM_CHIP_SIZE.height,
      width: MIRROR_ZOOM_CHIP_SIZE.width,
      height: MIRROR_ZOOM_CHIP_SIZE.height,
    });
  });

  test("a deck or toolbar across the bottom lifts it to the top right", () => {
    const deck: MirrorRect = { x: 0, y: 280, width: 400, height: 120 };
    expect(deriveZoomChipRect({ picture, avoid: [deck] })).toMatchObject({
      x: picture.x + picture.width - MIRROR_ZOOM_CHIP_INSET - MIRROR_ZOOM_CHIP_SIZE.width,
      y: picture.y + MIRROR_ZOOM_CHIP_INSET,
    });
  });

  test("a fold keeps its clearance: the chip moves to a free pane corner", () => {
    const hinge = {
      orientation: "vertical" as const,
      bent: true,
      rect: { x: 90, y: 0, width: 10, height: 500 },
    };
    const rect = deriveZoomChipRect({ picture, hinge });
    expect(rect).not.toBeNull();
    const crease: MirrorRect = {
      x: hinge.rect.x - MIRROR_HINGE_CLEARANCE,
      y: hinge.rect.y - MIRROR_HINGE_CLEARANCE,
      width: hinge.rect.width + 2 * MIRROR_HINGE_CLEARANCE,
      height: hinge.rect.height + 2 * MIRROR_HINGE_CLEARANCE,
    };
    expect(intersects(rect!, crease)).toBe(false);
  });

  test("no free corner, or no room for a 44 pt target, draws no chip", () => {
    expect(deriveZoomChipRect({ picture, avoid: [picture] })).toBeNull();
    expect(deriveZoomChipRect({ picture: { x: 0, y: 0, width: 60, height: 60 } })).toBeNull();
  });
});
