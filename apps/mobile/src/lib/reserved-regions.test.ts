/**
 * Pins the reserved-region geometry around a Duo hinge, a side status bar and
 * the status block: small synthetic metrics in, exact insets out. A flipped
 * comparison here puts a Mirror control under hardware, so every branch that
 * chooses a side, a boundary or the shared band gets a row.
 */

import { describe, expect, test } from "vite-plus/test";

import type { NativeLayoutMetrics, ReservedRegion } from "./reserved-regions.ts";
import {
  deriveBottomControlInsets,
  deriveContentSideInsets,
  deriveSharedTopBand,
} from "./reserved-regions.ts";

const WIDTH = 800;
const HEIGHT = 1000;

function metrics(overrides: Partial<NativeLayoutMetrics> = {}): NativeLayoutMetrics {
  return {
    width: WIDTH,
    height: HEIGHT,
    horizontalSizeClass: "regular",
    verticalBarEdge: "none",
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    reservedRegions: [],
    ...overrides,
  };
}

function division(x: number, width: number, height = HEIGHT): ReservedRegion {
  return { kind: "division", x, y: 0, width, height };
}

function occlusion(x: number, y: number, width: number, height: number): ReservedRegion {
  return { kind: "occlusion", x, y, width, height };
}

describe("deriveContentSideInsets", () => {
  type Case = {
    readonly name: string;
    readonly metrics: NativeLayoutMetrics | null;
    readonly expected: { readonly left: number; readonly right: number };
  };

  test.each<Case>([
    {
      name: "null metrics reserve nothing",
      metrics: null,
      expected: { left: 0, right: 0 },
    },
    {
      name: "no regions: the safe area is the frame",
      metrics: metrics({ safeArea: { top: 24, bottom: 34, left: 16, right: 20 } }),
      expected: { left: 16, right: 20 },
    },
    {
      name: "a division at the left edge starts the content after it",
      metrics: metrics({ reservedRegions: [division(0, 40)] }),
      expected: { left: 40, right: 0 },
    },
    {
      name: "a division at the right edge ends the content before it",
      metrics: metrics({ reservedRegions: [division(760, 40)] }),
      expected: { left: 0, right: 40 },
    },
    {
      name: "a division exactly on the safe left edge still pushes",
      metrics: metrics({
        safeArea: { top: 0, bottom: 0, left: 16, right: 0 },
        reservedRegions: [division(16, 20)],
      }),
      expected: { left: 36, right: 0 },
    },
    {
      name: "a division left of centre keeps the wider trailing side",
      metrics: metrics({ reservedRegions: [division(300, 8)] }),
      expected: { left: 308, right: 0 },
    },
    {
      name: "a centred division: a tie keeps the trailing side",
      metrics: metrics({ reservedRegions: [division(396, 8)] }),
      expected: { left: 404, right: 0 },
    },
    {
      name: "two divisions apply in order",
      metrics: metrics({ reservedRegions: [division(300, 8), division(600, 8)] }),
      expected: { left: 308, right: 200 },
    },
    {
      name: "two overlapping divisions never go past each other",
      metrics: metrics({ reservedRegions: [division(0, 500), division(400, 400)] }),
      expected: { left: 800, right: 0 },
    },
    {
      name: "a division under half the height is not full height",
      metrics: metrics({ reservedRegions: [division(0, 40, HEIGHT / 2 - 1)] }),
      expected: { left: 0, right: 0 },
    },
    {
      name: "a division at exactly half the height counts",
      metrics: metrics({ reservedRegions: [division(0, 40, HEIGHT / 2)] }),
      expected: { left: 40, right: 0 },
    },
    {
      name: "a division past the right edge is clamped away",
      metrics: metrics({ reservedRegions: [division(900, 50)] }),
      expected: { left: 0, right: 0 },
    },
    {
      name: "an occlusion is not a division",
      metrics: metrics({ reservedRegions: [occlusion(0, 0, 40, HEIGHT)] }),
      expected: { left: 0, right: 0 },
    },
  ])("$name", ({ metrics: input, expected }) => {
    expect(deriveContentSideInsets(input)).toEqual(expected);
  });
});

describe("deriveBottomControlInsets", () => {
  type Case = {
    readonly name: string;
    readonly metrics: NativeLayoutMetrics | null;
    readonly expected: { readonly left: number; readonly right: number; readonly bottom: number };
  };

  test.each<Case>([
    {
      name: "null metrics reserve nothing",
      metrics: null,
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "no regions: the safe area is the side frame and the floor stays the caller's",
      metrics: metrics({
        width: 400,
        safeArea: { top: 24, bottom: 34, left: 16, right: 20 },
      }),
      expected: { left: 16, right: 20, bottom: 0 },
    },
    {
      name: "a narrow bottom occlusion left of centre moves the left side",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(100, 900, 50, 100)],
      }),
      expected: { left: 150, right: 0, bottom: 0 },
    },
    {
      name: "a narrow bottom occlusion right of centre moves the right side",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(250, 900, 50, 100)],
      }),
      expected: { left: 0, right: 150, bottom: 0 },
    },
    {
      name: "a narrow bottom occlusion centred: a tie keeps the trailing side",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(175, 900, 50, 100)],
      }),
      expected: { left: 225, right: 0, bottom: 0 },
    },
    {
      name: "a bottom occlusion as wide as the content raises the bottom to its top",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(0, 900, 400, 100)],
      }),
      expected: { left: 0, right: 0, bottom: 100 },
    },
    {
      name: "a top-edge occlusion does not move the bottom",
      metrics: metrics({
        width: 400,
        safeArea: { top: 24, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(100, 0, 50, 40)],
      }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "an occlusion above the bottom safe area is ignored",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(100, 600, 50, 100)],
      }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "an occlusion reaching exactly the bottom safe area applies",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(100, 866, 50, 100)],
      }),
      expected: { left: 150, right: 0, bottom: 0 },
    },
    {
      name: "one point above the bottom safe area does not",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(100, 865, 50, 100)],
      }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "a full-height division splits the frame but reserves no bottom",
      metrics: metrics({
        width: 400,
        reservedRegions: [division(0, 100)],
      }),
      expected: { left: 100, right: 0, bottom: 0 },
    },
    {
      name: "a wide occlusion measures against the narrowed frame",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [division(0, 100), occlusion(100, 900, 300, 100)],
      }),
      expected: { left: 100, right: 0, bottom: 100 },
    },
    {
      name: "an occlusion left of the narrowed frame is skipped",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [division(0, 100), occlusion(50, 900, 40, 100)],
      }),
      expected: { left: 100, right: 0, bottom: 0 },
    },
    {
      name: "a bottom occlusion keeps the safe right inset in the result",
      metrics: metrics({
        width: 400,
        safeArea: { top: 0, bottom: 34, left: 16, right: 20 },
        reservedRegions: [occlusion(100, 900, 50, 100)],
      }),
      expected: { left: 150, right: 20, bottom: 0 },
    },
  ])("$name", ({ metrics: input, expected }) => {
    expect(deriveBottomControlInsets(input)).toEqual(expected);
  });
});

describe("deriveSharedTopBand", () => {
  // The folded Duo: a 466 pt wide band with the status block at one end.
  const duo = (overrides: Partial<NativeLayoutMetrics> = {}): NativeLayoutMetrics =>
    metrics({
      width: 466,
      height: 678,
      hasHinge: true,
      safeArea: { top: 24, bottom: 34, left: 0, right: 0 },
      ...overrides,
    });

  type Case = {
    readonly name: string;
    readonly metrics: NativeLayoutMetrics | null;
    readonly expected: {
      readonly height: number;
      readonly left: number;
      readonly right: number;
    } | null;
  };

  test.each<Case>([
    {
      name: "null metrics have no band",
      metrics: null,
      expected: null,
    },
    {
      name: "no hinge reported: no band even with a status block",
      metrics: metrics({
        width: 466,
        height: 678,
        safeArea: { top: 24, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(266, 0, 200, 82)],
      }),
      expected: null,
    },
    {
      name: "hinge false: no band",
      metrics: duo({ hasHinge: false, reservedRegions: [occlusion(266, 0, 200, 82)] }),
      expected: null,
    },
    {
      name: "hinge true but no regions: no band",
      metrics: duo(),
      expected: null,
    },
    {
      name: "the status block at the right end frees the left",
      metrics: duo({ reservedRegions: [occlusion(266, 0, 200, 82)] }),
      expected: { height: 82, left: 0, right: 200 },
    },
    {
      name: "the status block at the left end frees the right",
      metrics: duo({ reservedRegions: [occlusion(0, 0, 200, 82)] }),
      expected: { height: 82, left: 200, right: 0 },
    },
    {
      name: "a block straddling the middle shares nothing",
      metrics: duo({ reservedRegions: [occlusion(200, 0, 200, 82)] }),
      expected: null,
    },
    {
      name: "a right block starting exactly at the middle takes the right branch",
      metrics: duo({ reservedRegions: [occlusion(233, 0, 100, 40)] }),
      expected: { height: 40, left: 0, right: 233 },
    },
    {
      name: "a left block ending exactly at the middle takes the left branch",
      metrics: duo({ reservedRegions: [occlusion(0, 0, 233, 40)] }),
      expected: { height: 40, left: 233, right: 0 },
    },
    {
      name: "a left block one point past the middle shares nothing",
      metrics: duo({ reservedRegions: [occlusion(0, 0, 234, 40)] }),
      expected: null,
    },
    {
      name: "a right block need not touch the right edge",
      metrics: duo({ reservedRegions: [occlusion(300, 0, 100, 40)] }),
      expected: { height: 40, left: 0, right: 166 },
    },
    {
      name: "the largest top occlusion wins, not the first",
      metrics: duo({ reservedRegions: [occlusion(0, 0, 50, 40), occlusion(266, 0, 200, 82)] }),
      expected: { height: 82, left: 0, right: 200 },
    },
    {
      name: "largest is by area, not width",
      metrics: duo({ reservedRegions: [occlusion(266, 0, 100, 82), occlusion(0, 0, 200, 40)] }),
      expected: { height: 82, left: 0, right: 200 },
    },
    {
      name: "the band height clears the deeper of the safe top and the block",
      metrics: duo({
        safeArea: { top: 100, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(233, 0, 100, 40)],
      }),
      expected: { height: 100, left: 0, right: 233 },
    },
    {
      name: "a full-height side bar starting at the top is not the status block",
      metrics: duo({ reservedRegions: [occlusion(410, 0, 56, 678)] }),
      expected: null,
    },
    {
      name: "a full-height side bar yields to the real status block",
      metrics: duo({ reservedRegions: [occlusion(410, 0, 56, 678), occlusion(0, 0, 100, 82)] }),
      expected: { height: 82, left: 100, right: 0 },
    },
    {
      name: "an occlusion below the top edge is not the status block",
      metrics: duo({ reservedRegions: [occlusion(266, 10, 200, 82)] }),
      expected: null,
    },
    {
      name: "a division is not an occlusion",
      metrics: duo({ reservedRegions: [division(266, 200)] }),
      expected: null,
    },
    {
      name: "a zero safe top still takes the block's height",
      metrics: duo({
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(266, 0, 200, 82)],
      }),
      expected: { height: 82, left: 0, right: 200 },
    },
  ])("$name", ({ metrics: input, expected }) => {
    expect(deriveSharedTopBand(input)).toEqual(expected);
  });
});
