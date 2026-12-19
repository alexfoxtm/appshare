/**
 * Reserved-region geometry: where Mirror content and controls sit around a Duo
 * hinge, a side status bar and the status block. Small synthetic metrics,
 * table-driven; no snapshots.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveBottomControlInsets,
  deriveContentSideInsets,
  deriveSharedTopBand,
  type NativeLayoutMetrics,
  type ReservedRegion,
} from "./reserved-regions.ts";

const WIDTH = 1000;
const HEIGHT = 800;

const metrics = (overrides: Partial<NativeLayoutMetrics> = {}): NativeLayoutMetrics => ({
  width: WIDTH,
  height: HEIGHT,
  horizontalSizeClass: "regular",
  verticalBarEdge: "none",
  safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
  reservedRegions: [],
  ...overrides,
});

const division = (x: number, width: number, height = HEIGHT): ReservedRegion => ({
  kind: "division",
  x,
  y: 0,
  width,
  height,
});

const occlusion = (x: number, y: number, width: number, height: number): ReservedRegion => ({
  kind: "occlusion",
  x,
  y,
  width,
  height,
});

describe("deriveContentSideInsets", () => {
  type Case = {
    readonly name: string;
    readonly input: NativeLayoutMetrics | null;
    readonly expected: { readonly left: number; readonly right: number };
  };

  test.each<Case>([
    { name: "null metrics are no insets", input: null, expected: { left: 0, right: 0 } },
    {
      name: "no regions: the safe area comes back as left and right",
      input: metrics({ safeArea: { top: 24, bottom: 34, left: 16, right: 20 } }),
      expected: { left: 16, right: 20 },
    },
    {
      name: "a full-height division on the left edge starts content at its right end",
      input: metrics({ reservedRegions: [division(0, 100)] }),
      expected: { left: 100, right: 0 },
    },
    {
      name: "a full-height division on the right edge ends content at its left edge",
      input: metrics({ reservedRegions: [division(900, 100)] }),
      expected: { left: 0, right: 100 },
    },
    {
      name: "a division spanning the window leaves content after it",
      input: metrics({ reservedRegions: [division(0, WIDTH)] }),
      expected: { left: WIDTH, right: 0 },
    },
    {
      name: "a division exactly half the window height still divides",
      input: metrics({ reservedRegions: [division(0, 100, HEIGHT / 2)] }),
      expected: { left: 100, right: 0 },
    },
    {
      name: "a division under half the height is not a full-height division",
      input: metrics({ reservedRegions: [division(0, 100, HEIGHT / 2 - 1)] }),
      expected: { left: 0, right: 0 },
    },
    {
      name: "a full-height occlusion never counts as a division",
      input: metrics({ reservedRegions: [occlusion(0, 0, 100, HEIGHT)] }),
      expected: { left: 0, right: 0 },
    },
    {
      name: "a middle division: the wider remaining side wins",
      input: metrics({ reservedRegions: [division(100, 20)] }),
      expected: { left: 120, right: 0 },
    },
    {
      name: "a middle division near the right edge: content keeps the left side",
      input: metrics({ reservedRegions: [division(800, 20)] }),
      expected: { left: 0, right: 200 },
    },
    {
      name: "an exact tie keeps the right side",
      input: metrics({ reservedRegions: [division(490, 20)] }),
      expected: { left: 510, right: 0 },
    },
    {
      name: "the safe area is the starting span, not the window",
      input: metrics({
        safeArea: { top: 0, bottom: 0, left: 16, right: 20 },
        reservedRegions: [division(100, 20)],
      }),
      expected: { left: 120, right: 20 },
    },
    {
      name: "a zero-width full-height division keeps the current insets",
      input: metrics({ reservedRegions: [division(100, 0)] }),
      expected: { left: 0, right: 0 },
    },
    {
      name: "a division behind the safe area is ignored",
      input: metrics({
        safeArea: { top: 0, bottom: 0, left: 100, right: 0 },
        reservedRegions: [division(0, 50)],
      }),
      expected: { left: 100, right: 0 },
    },
    {
      name: "two divisions apply in order",
      input: metrics({ reservedRegions: [division(0, 100), division(100, 50)] }),
      expected: { left: 150, right: 0 },
    },
    {
      name: "a division already swallowed by an earlier one changes nothing",
      input: metrics({ reservedRegions: [division(0, 100), division(0, 50)] }),
      expected: { left: 100, right: 0 },
    },
    {
      name: "overlapping divisions never go negative",
      input: metrics({ reservedRegions: [division(0, 600), division(400, 600)] }),
      expected: { left: WIDTH, right: 0 },
    },
  ])("$name", ({ input, expected }) => {
    expect(deriveContentSideInsets(input)).toEqual(expected);
  });
});

describe("deriveBottomControlInsets", () => {
  type Case = {
    readonly name: string;
    readonly input: NativeLayoutMetrics | null;
    readonly expected: { readonly left: number; readonly right: number; readonly bottom: number };
  };

  test.each<Case>([
    { name: "null metrics are no insets", input: null, expected: { left: 0, right: 0, bottom: 0 } },
    {
      // `bottom` is the reservation beyond the safe area, so no region means none.
      name: "no regions: the safe area comes back as left and right only",
      input: metrics({ safeArea: { top: 24, bottom: 34, left: 16, right: 20 } }),
      expected: { left: 16, right: 20, bottom: 0 },
    },
    {
      name: "a full-height division on the left edge starts controls at its right end",
      input: metrics({ reservedRegions: [division(0, 100)] }),
      expected: { left: 100, right: 0, bottom: 0 },
    },
    {
      name: "a full-height division on the right edge ends controls at its left edge",
      input: metrics({ reservedRegions: [division(900, 100)] }),
      expected: { left: 0, right: 100, bottom: 0 },
    },
    {
      name: "a narrow bottom occlusion picks the wider side",
      input: metrics({ reservedRegions: [occlusion(100, 700, 100, 100)] }),
      expected: { left: 200, right: 0, bottom: 0 },
    },
    {
      name: "a narrow bottom occlusion near the right edge keeps the left side",
      input: metrics({ reservedRegions: [occlusion(800, 700, 100, 100)] }),
      expected: { left: 0, right: 200, bottom: 0 },
    },
    {
      name: "an exact tie keeps the right side",
      input: metrics({ reservedRegions: [occlusion(490, 700, 20, 100)] }),
      expected: { left: 510, right: 0, bottom: 0 },
    },
    {
      name: "an occlusion as wide as the content raises the bottom to its top",
      input: metrics({ reservedRegions: [occlusion(0, 700, WIDTH, 100)] }),
      expected: { left: 0, right: 0, bottom: 100 },
    },
    {
      name: "a wider-than-content occlusion still raises the bottom",
      input: metrics({ reservedRegions: [occlusion(0, 700, WIDTH + 200, 100)] }),
      expected: { left: 0, right: 0, bottom: 100 },
    },
    {
      name: "a top-edge region does not move the bottom",
      input: metrics({ reservedRegions: [occlusion(0, 0, WIDTH, 100)] }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "a zero-height region is ignored",
      input: metrics({ reservedRegions: [occlusion(0, 700, WIDTH, 0)] }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "a region below the window never makes the bottom negative",
      input: metrics({ reservedRegions: [occlusion(0, HEIGHT + 100, WIDTH, 100)] }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "a zero-height region on the safe floor is still ignored",
      input: metrics({
        safeArea: { top: 0, bottom: 100, left: 0, right: 0 },
        reservedRegions: [occlusion(0, 700, WIDTH, 0)],
      }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "an occlusion reaching the safe floor counts",
      input: metrics({
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(0, 700, WIDTH, 66)],
      }),
      expected: { left: 0, right: 0, bottom: 100 },
    },
    {
      name: "an occlusion ending above the safe floor is ignored",
      input: metrics({
        safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
        reservedRegions: [occlusion(0, 700, WIDTH, 65)],
      }),
      expected: { left: 0, right: 0, bottom: 0 },
    },
    {
      name: "a bottom occlusion after a side division keeps the narrowed span",
      input: metrics({
        reservedRegions: [division(0, 100), occlusion(850, 700, 100, 100)],
      }),
      expected: { left: 100, right: 150, bottom: 0 },
    },
  ])("$name", ({ input, expected }) => {
    expect(deriveBottomControlInsets(input)).toEqual(expected);
  });
});

describe("deriveSharedTopBand", () => {
  type Input = Parameters<typeof deriveSharedTopBand>[0];
  type Case = {
    readonly name: string;
    readonly input: Input;
    readonly expected: {
      readonly height: number;
      readonly left: number;
      readonly right: number;
    } | null;
  };

  const band = (overrides: Partial<NativeLayoutMetrics> = {}) =>
    metrics({ hasHinge: true, ...overrides });

  test.each<Case>([
    { name: "null metrics share nothing", input: null, expected: null },
    {
      name: "no hinge: a status block is not shared",
      input: band({ hasHinge: false, reservedRegions: [occlusion(800, 0, 200, 60)] }),
      expected: null,
    },
    {
      name: "an absent hinge flag shares nothing",
      input: metrics({ reservedRegions: [occlusion(800, 0, 200, 60)] }),
      expected: null,
    },
    { name: "a hinge with no top occlusion shares nothing", input: band(), expected: null },
    {
      name: "a block at the right end frees the rest of the band",
      input: band({ reservedRegions: [occlusion(800, 0, 200, 60)] }),
      expected: { height: 60, left: 0, right: 200 },
    },
    {
      name: "a block starting exactly at the middle counts as the right end",
      input: band({ reservedRegions: [occlusion(500, 0, 200, 60)] }),
      expected: { height: 60, left: 0, right: 500 },
    },
    {
      name: "a block at the left end frees the rest of the band",
      input: band({ reservedRegions: [occlusion(0, 0, 200, 60)] }),
      expected: { height: 60, left: 200, right: 0 },
    },
    {
      name: "a block ending exactly at the middle counts as the left end",
      input: band({ reservedRegions: [occlusion(300, 0, 200, 60)] }),
      expected: { height: 60, left: 500, right: 0 },
    },
    {
      name: "a block straddling the middle shares nothing",
      input: band({ reservedRegions: [occlusion(400, 0, 200, 60)] }),
      expected: null,
    },
    {
      name: "an occlusion below the top edge is not the status block",
      input: band({ reservedRegions: [occlusion(800, 1, 200, 60)] }),
      expected: null,
    },
    {
      name: "the band is as tall as the safe top when that is deeper",
      input: band({
        safeArea: { top: 90, bottom: 0, left: 0, right: 0 },
        reservedRegions: [occlusion(800, 0, 200, 60)],
      }),
      expected: { height: 90, left: 0, right: 200 },
    },
    {
      name: "the band is as tall as the block when that is deeper",
      input: band({
        safeArea: { top: 24, bottom: 0, left: 0, right: 0 },
        reservedRegions: [occlusion(800, 0, 200, 60)],
      }),
      expected: { height: 60, left: 0, right: 200 },
    },
    {
      name: "a full-height side bar at the top is not the status block",
      input: band({ reservedRegions: [occlusion(0, 0, 100, HEIGHT)] }),
      expected: null,
    },
    {
      name: "an occlusion exactly half the window height is not the status block",
      input: band({ reservedRegions: [occlusion(0, 0, 100, HEIGHT / 2)] }),
      expected: null,
    },
    {
      name: "the side bar is ignored and the status block is used",
      input: band({
        reservedRegions: [occlusion(0, 0, 100, HEIGHT), occlusion(800, 0, 200, 60)],
      }),
      expected: { height: 60, left: 0, right: 200 },
    },
    {
      name: "the largest top occlusion wins, whatever the order",
      input: band({ reservedRegions: [occlusion(900, 0, 37, 37), occlusion(800, 0, 200, 82)] }),
      expected: { height: 82, left: 0, right: 200 },
    },
    {
      name: "the largest top occlusion wins in the other order too",
      input: band({ reservedRegions: [occlusion(800, 0, 200, 82), occlusion(900, 0, 37, 37)] }),
      expected: { height: 82, left: 0, right: 200 },
    },
    {
      name: "an exact area tie keeps the first block",
      input: band({ reservedRegions: [occlusion(800, 0, 100, 60), occlusion(900, 0, 100, 60)] }),
      expected: { height: 60, left: 0, right: 200 },
    },
    {
      name: "a top division is not a status block",
      input: band({ reservedRegions: [division(0, WIDTH, 40)] }),
      expected: null,
    },
  ])("$name", ({ input, expected }) => {
    expect(deriveSharedTopBand(input)).toEqual(expected);
  });
});
