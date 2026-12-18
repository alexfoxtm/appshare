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
});
