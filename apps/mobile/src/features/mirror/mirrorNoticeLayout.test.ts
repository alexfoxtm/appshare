/**
 * Vectors for `deriveMirrorNoticeLayout`: the banner starts at the stream's
 * top, inside the safe area, and both the banner and its settled chip end
 * before the stream's bottom third. The chip attaches to whichever bar is
 * drawn: under the top bar, beside an edge bar.
 */

import { describe, expect, test } from "vite-plus/test";

import type { MirrorPanelPadding, MirrorRect } from "./mirrorLayout.ts";
import {
  deriveMirrorNoticeLayout,
  MIRROR_NOTICE_CHIP_MAX_WIDTH,
  type MirrorNoticeBar,
} from "./mirrorNoticeLayout.ts";

const NO_PADDING: MirrorPanelPadding = { top: 0, right: 0, bottom: 0, left: 0 };

function bottomOf(rect: MirrorRect): number {
  return rect.y + rect.height;
}

/** The first line of the picture's bottom third. */
function bottomThird(picture: MirrorRect): number {
  return picture.y + (picture.height * 2) / 3;
}

describe("deriveMirrorNoticeLayout", () => {
  test("the banner starts at the stream top and the chip hangs under the top bar", () => {
    const picture: MirrorRect = { x: 0, y: 100, width: 400, height: 600 };
    const bar: MirrorNoticeBar = {
      edge: "top",
      rect: { x: 0, y: 47, width: 400, height: 52 },
    };
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: NO_PADDING,
      safeTop: 47,
      bar,
    });
    expect(layout.banner.y).toBeGreaterThanOrEqual(47);
    expect(layout.banner.y).toBeGreaterThanOrEqual(picture.y);
    expect(layout.chip.y).toBeGreaterThanOrEqual(47);
    expect(layout.chip.y).toBeGreaterThanOrEqual(bar.rect.y + bar.rect.height);
    expect(bottomOf(layout.banner)).toBeLessThanOrEqual(bottomThird(picture));
    expect(bottomOf(layout.chip)).toBeLessThanOrEqual(bottomThird(picture));
  });

  test("a right edge bar keeps the chip in the stream, clear of the bar", () => {
    const picture: MirrorRect = { x: 0, y: 0, width: 350, height: 800 };
    const bar: MirrorNoticeBar = {
      edge: "right",
      rect: { x: 350, y: 0, width: 50, height: 800 },
    };
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: NO_PADDING,
      safeTop: 47,
      bar,
    });
    expect(layout.banner.y).toBeGreaterThanOrEqual(47);
    expect(layout.chip.y).toBeGreaterThanOrEqual(47);
    expect(layout.chip.x + layout.chip.width).toBeLessThanOrEqual(bar.rect.x);
    expect(layout.chip.width).toBeLessThanOrEqual(MIRROR_NOTICE_CHIP_MAX_WIDTH);
    expect(bottomOf(layout.chip)).toBeLessThanOrEqual(bottomThird(picture));
  });

  test("a left edge bar puts the chip to its right", () => {
    const picture: MirrorRect = { x: 50, y: 0, width: 300, height: 800 };
    const bar: MirrorNoticeBar = {
      edge: "left",
      rect: { x: 0, y: 0, width: 50, height: 800 },
    };
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: NO_PADDING,
      safeTop: 47,
      bar,
    });
    expect(layout.chip.x).toBeGreaterThanOrEqual(bar.rect.x + bar.rect.width);
    expect(layout.chip.y).toBeGreaterThanOrEqual(47);
    expect(bottomOf(layout.chip)).toBeLessThanOrEqual(bottomThird(picture));
  });

  test("the safe top and the panel padding bound the banner", () => {
    const picture: MirrorRect = { x: 0, y: 100, width: 400, height: 600 };
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: { top: 40, right: 20, bottom: 0, left: 10 },
      safeTop: 200,
      bar: null,
    });
    expect(layout.banner.y).toBeGreaterThanOrEqual(200);
    expect(layout.banner.x).toBeGreaterThanOrEqual(10);
    expect(layout.banner.x + layout.banner.width).toBeLessThanOrEqual(380);
    expect(bottomOf(layout.banner)).toBeLessThanOrEqual(bottomThird(picture));
  });

  test("a short stream clamps the notice instead of drawing past it", () => {
    const picture: MirrorRect = { x: 0, y: 100, width: 100, height: 60 };
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: NO_PADDING,
      safeTop: 0,
      bar: null,
    });
    for (const rect of [layout.banner, layout.chip]) {
      expect(rect.width).toBeGreaterThanOrEqual(0);
      expect(rect.height).toBeGreaterThanOrEqual(0);
      expect(bottomOf(rect)).toBeLessThanOrEqual(bottomThird(picture) + 1e-9);
    }
  });

  test("the bar-less settled chip sits at the banner's trailing edge", () => {
    const layout = deriveMirrorNoticeLayout({
      picture: { x: 0, y: 100, width: 400, height: 600 },
      padding: { top: 40, right: 20, bottom: 0, left: 10 },
      safeTop: 200,
      bar: null,
    });
    expect(layout.banner).toEqual({
      x: 22,
      y: 212,
      width: 346,
      height: 500 / 3 - 24,
    });
    expect(layout.chip).toEqual({ x: 148, y: 212, width: 220, height: 28 });
  });

  test.each([
    {
      name: "a 132 pt band keeps the 12 pt inset",
      picture: { x: 0, y: 100, width: 400, height: 132 },
      bannerY: 112,
      bannerHeight: 20,
      chipWidth: 220,
      chipHeight: 20,
    },
    {
      name: "a 129 pt band drops the inset",
      picture: { x: 0, y: 100, width: 400, height: 129 },
      bannerY: 100,
      bannerHeight: 43,
      chipWidth: 220,
      chipHeight: 28,
    },
  ])("$name", ({ picture, bannerY, bannerHeight, chipWidth, chipHeight }) => {
    const layout = deriveMirrorNoticeLayout({
      picture,
      padding: NO_PADDING,
      safeTop: 0,
      bar: null,
    });
    expect(layout.banner.y).toBe(bannerY);
    expect(layout.banner.height).toBe(bannerHeight);
    expect(layout.chip.width).toBe(chipWidth);
    expect(layout.chip.height).toBe(chipHeight);
    expect(layout.chip.y).toBe(bannerY);
  });

  test.each([
    {
      name: "clamps a safe top past the picture bottom",
      picture: { x: 0, y: 100, width: 400, height: 600 },
      padding: NO_PADDING,
      safeTop: 900,
      banner: { x: 0, y: 700, width: 400, height: 0 },
      chip: { x: 180, y: 700, width: 220, height: 0 },
    },
    {
      name: "clamps a negative safe top to the picture top",
      picture: { x: 0, y: 0, width: 400, height: 600 },
      padding: NO_PADDING,
      safeTop: -50,
      banner: { x: 12, y: 12, width: 376, height: 176 },
      chip: { x: 168, y: 12, width: 220, height: 28 },
    },
    {
      name: "a huge bottom padding collapses the band",
      picture: { x: 0, y: 100, width: 400, height: 600 },
      padding: { top: 0, right: 0, bottom: 700, left: 0 },
      safeTop: 0,
      banner: { x: 0, y: 100, width: 400, height: 0 },
      chip: { x: 180, y: 100, width: 220, height: 0 },
    },
  ])("$name", ({ picture, padding, safeTop, banner, chip }) => {
    const layout = deriveMirrorNoticeLayout({ picture, padding, safeTop, bar: null });
    expect(layout.banner).toEqual(banner);
    expect(layout.chip).toEqual(chip);
  });

  test.each([
    {
      name: "clamps the chip to the banner's left edge and hangs it below the bar",
      bar: { edge: "top", rect: { x: 20, y: 47, width: 200, height: 80 } },
      chip: { x: 12, y: 135, width: 220, height: 28 },
    },
    {
      name: "keeps the chip at the bar's trailing edge and clamps it to the banner top",
      bar: { edge: "top", rect: { x: 250, y: 47, width: 150, height: 52 } },
      chip: { x: 168, y: 112, width: 220, height: 28 },
    },
  ] as const)("the top bar $name", ({ bar, chip }) => {
    const layout = deriveMirrorNoticeLayout({
      picture: { x: 0, y: 100, width: 400, height: 600 },
      padding: NO_PADDING,
      safeTop: 47,
      bar,
    });
    expect(layout.banner).toEqual({ x: 12, y: 112, width: 376, height: 176 });
    expect(layout.chip).toEqual(chip);
  });

  test.each([
    {
      edge: "left",
      bar: { edge: "left", rect: { x: 0, y: 0, width: 50, height: 800 } },
      chip: { x: 58, y: 59, width: 220, height: 28 },
    },
    {
      edge: "right",
      bar: { edge: "right", rect: { x: 350, y: 0, width: 50, height: 800 } },
      chip: { x: 122, y: 59, width: 220, height: 28 },
    },
  ] as const)("a $edge edge bar places the chip beside it", ({ bar, chip }) => {
    const layout = deriveMirrorNoticeLayout({
      picture: { x: 0, y: 0, width: 400, height: 800 },
      padding: NO_PADDING,
      safeTop: 47,
      bar,
    });
    expect(layout.banner).toEqual({ x: 12, y: 59, width: 376, height: 227 });
    expect(layout.chip).toEqual(chip);
  });

  test("padding past the picture collapses the width and a narrow stream caps the chip", () => {
    const collapsed = deriveMirrorNoticeLayout({
      picture: { x: 0, y: 0, width: 100, height: 300 },
      padding: { top: 0, right: 80, bottom: 0, left: 80 },
      safeTop: 0,
      bar: null,
    });
    expect(collapsed.banner).toEqual({ x: 8, y: 12, width: 0, height: 76 });
    expect(collapsed.chip).toEqual({ x: 8, y: 12, width: 0, height: 28 });

    const narrow = deriveMirrorNoticeLayout({
      picture: { x: 0, y: 0, width: 180, height: 600 },
      padding: NO_PADDING,
      safeTop: 0,
      bar: null,
    });
    expect(narrow.banner).toEqual({ x: 12, y: 12, width: 156, height: 176 });
    expect(narrow.chip).toEqual({ x: 12, y: 12, width: 156, height: 28 });
  });
});
