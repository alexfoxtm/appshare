/**
 * Vectors for `deriveZoomChipRect`: the chip keeps to the picture slot, tries
 * the top corners first, steps around the trackpad deck and a fold, and gives
 * up when no corner is free. Behaviour only: no source-text assertions.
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
  test("a free slot puts the chip top-left, inset like the notice", () => {
    expect(deriveZoomChipRect({ picture })).toEqual({
      x: picture.x + MIRROR_ZOOM_CHIP_INSET,
      y: picture.y + MIRROR_ZOOM_CHIP_INSET,
      width: MIRROR_ZOOM_CHIP_SIZE.width,
      height: MIRROR_ZOOM_CHIP_SIZE.height,
    });
  });

  test("the trackpad deck pushes it to the other corner instead of covering it", () => {
    const deck: MirrorRect = { x: 0, y: 100, width: 200, height: 120 };
    const rect = deriveZoomChipRect({ picture, avoid: [deck] });
    expect(rect).not.toBeNull();
    expect(intersects(rect!, deck)).toBe(false);
    expect(rect).toMatchObject({
      x: picture.x + picture.width - MIRROR_ZOOM_CHIP_INSET - MIRROR_ZOOM_CHIP_SIZE.width,
      y: picture.y + MIRROR_ZOOM_CHIP_INSET,
    });
  });

  test("a deck across the top drops it below", () => {
    const deck: MirrorRect = { x: 0, y: 100, width: 400, height: 120 };
    const rect = deriveZoomChipRect({ picture, avoid: [deck] });
    expect(rect).not.toBeNull();
    expect(intersects(rect!, deck)).toBe(false);
    expect(rect!.y).toBeGreaterThan(deck.y + deck.height);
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

  test("a fold outside the slot blocks nothing", () => {
    const hinge = {
      orientation: "horizontal" as const,
      bent: true,
      rect: { x: 0, y: 500, width: 400, height: 10 },
    };
    expect(deriveZoomChipRect({ picture, hinge })).toMatchObject({ x: 12, y: 112 });
  });

  test("no free corner leaves it out rather than covering a control", () => {
    expect(deriveZoomChipRect({ picture, avoid: [picture] })).toBeNull();
  });

  test("a picture too small for a 44 pt target draws no chip", () => {
    expect(deriveZoomChipRect({ picture: { x: 0, y: 0, width: 60, height: 60 } })).toBeNull();
  });

  test("the chip never leaves the picture slot", () => {
    const tight: MirrorRect = {
      x: 5,
      y: 7,
      width: MIRROR_ZOOM_CHIP_SIZE.width + 2 * MIRROR_ZOOM_CHIP_INSET,
      height: MIRROR_ZOOM_CHIP_SIZE.height + 2 * MIRROR_ZOOM_CHIP_INSET,
    };
    const rect = deriveZoomChipRect({ picture: tight });
    expect(rect).not.toBeNull();
    expect(rect!.x).toBeGreaterThanOrEqual(tight.x);
    expect(rect!.y).toBeGreaterThanOrEqual(tight.y);
    expect(rect!.x + rect!.width).toBeLessThanOrEqual(tight.x + tight.width);
    expect(rect!.y + rect!.height).toBeLessThanOrEqual(tight.y + tight.height);
  });
});
