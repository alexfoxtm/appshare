/**
 * Chrome geometry matrix from the Neon rail spec: one horizontal grammar for
 * Galaxy and iPad (top bar + bottom corner band), the right rail only for the
 * Duo, the banner and IME bands reserved before the picture, and the picture
 * slot never overlapping a control.
 */

import { describe, expect, test } from "vite-plus/test";

import { deriveMirrorChrome, mirrorChromeDevice, type MirrorChromeInput } from "./mirrorChrome.ts";
import type { MirrorHinge, MirrorRect } from "./mirrorLayout.ts";

const overlap = (a: MirrorRect, b: MirrorRect): boolean =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

const base = (overrides: Partial<MirrorChromeInput> = {}): MirrorChromeInput => ({
  window: { width: 712, height: 844 },
  safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
  platform: "android",
  hinge: null,
  keyboardReservedHeight: 0,
  ...overrides,
});

const verticalHinge = (x: number, height: number): MirrorHinge => ({
  orientation: "vertical",
  bent: true,
  rect: { x, y: 0, width: 8, height },
});

const horizontalHinge = (y: number, width: number): MirrorHinge => ({
  orientation: "horizontal",
  bent: true,
  rect: { x: 0, y, width, height: 8 },
});

describe("device class resolution", () => {
  test("Android is the Galaxy chrome whatever the hinge says", () => {
    expect(mirrorChromeDevice({ platform: "android", hinge: null })).toBe("galaxy");
    expect(mirrorChromeDevice({ platform: "android", hinge: verticalHinge(400, 844) })).toBe(
      "galaxy",
    );
    expect(mirrorChromeDevice({ platform: "android", hinge: horizontalHinge(420, 712) })).toBe(
      "galaxy",
    );
  });

  test("iOS is the Duo only with a vertical division, the iPad otherwise", () => {
    expect(mirrorChromeDevice({ platform: "ios", hinge: null })).toBe("ipad");
    expect(mirrorChromeDevice({ platform: "ios", hinge: horizontalHinge(420, 820) })).toBe("ipad");
    expect(mirrorChromeDevice({ platform: "ios", hinge: verticalHinge(410, 1180) })).toBe("duo");
  });
});

describe("reserved bands and picture slot", () => {
  test("Galaxy folded portrait: top bar, bottom corner band, content between", () => {
    const chrome = deriveMirrorChrome(
      base({
        window: { width: 360, height: 840 },
        safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      }),
    );
    expect(chrome.device).toBe("galaxy");
    expect(chrome.vertical).toBe(false);
    expect(chrome.topBar).toEqual({ x: 0, y: 24, width: 360, height: 56 });
    expect(chrome.bottomBand).toEqual({ x: 0, y: 768, width: 360, height: 56 });
    expect(chrome.keyboardButton).toEqual({ x: 300, y: 772, width: 48, height: 48 });
    expect(chrome.clipboardButton).toBeNull();
    expect(chrome.content).toEqual({ x: 0, y: 84, width: 360, height: 680 });
    // Nothing overlaps: bar and picture, band and picture.
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
    expect(overlap(chrome.content, chrome.bottomBand)).toBe(false);
  });

  test("Galaxy unfolded flat: full width content, no right column", () => {
    for (const window of [
      { width: 712, height: 844 },
      { width: 844, height: 712 },
    ]) {
      const chrome = deriveMirrorChrome(base({ window }));
      expect(chrome.device).toBe("galaxy");
      expect(chrome.duoRail).toBeNull();
      expect(chrome.topBar).not.toBeNull();
      // Edge-to-edge: the picture slot is the full safe width.
      expect(chrome.content.width).toBe(window.width);
    }
  });

  test("Galaxy book posture (vertical hinge) still docks the top bar, never the right rail", () => {
    const chrome = deriveMirrorChrome(
      base({ window: { width: 712, height: 844 }, hinge: verticalHinge(356, 844) }),
    );
    expect(chrome.device).toBe("galaxy");
    expect(chrome.duoRail).toBeNull();
    expect(chrome.vertical).toBe(false);
    expect(chrome.topBar).toEqual({ x: 0, y: 24, width: 712, height: 56 });
    expect(chrome.content.width).toBe(712);
  });

  test("Galaxy tabletop: content ends above the horizontal hinge, buttons in the lower deck", () => {
    const chrome = deriveMirrorChrome(
      base({ window: { width: 712, height: 844 }, hinge: horizontalHinge(400, 712) }),
    );
    expect(chrome.content.y + chrome.content.height).toBe(400 - 8);
    expect(chrome.bottomBand.y).toBe(844 - 16 - 56);
    expect(chrome.content.y + chrome.content.height).toBeLessThanOrEqual(chrome.bottomBand.y);
  });

  test("iPad portrait and landscape: top bar clears the status area, never a right rail", () => {
    for (const window of [
      { width: 820, height: 1180 },
      { width: 1180, height: 820 },
    ]) {
      const chrome = deriveMirrorChrome(
        base({
          platform: "ios",
          window,
          safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
        }),
      );
      expect(chrome.device).toBe("ipad");
      expect(chrome.duoRail).toBeNull();
      expect(chrome.topBar).toEqual({ x: 0, y: 28, width: window.width, height: 52 });
      expect(chrome.content.width).toBe(window.width);
    }
  });

  test("Duo portrait: 56 pt right rail under the pill, picture on the left screen", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
      }),
    );
    expect(chrome.device).toBe("duo");
    expect(chrome.vertical).toBe(true);
    expect(chrome.topBar).toBeNull();
    expect(chrome.duoRail).toEqual({ x: 836, y: 72, width: 56, height: 258 });
    // The unrestricted budget holds the full five-button stack, Help included.
    expect(chrome.duoRailFitsHelp).toBe(true);
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 438, height: 1298 });
    expect(overlap(chrome.content, chrome.duoRail!)).toBe(false);
  });

  test("Duo landscape: the same rail anchor, picture on the left screen", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 1350, height: 900 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(671, 900),
      }),
    );
    expect(chrome.duoRail).toEqual({ x: 1286, y: 72, width: 56, height: 258 });
    expect(chrome.duoRailFitsHelp).toBe(true);
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 663, height: 848 });
    expect(overlap(chrome.content, chrome.duoRail!)).toBe(false);
  });

  test("Duo notice banner stays on the left screen above the picture", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
        bannerHeight: 48,
      }),
    );
    expect(chrome.banner).toEqual({ x: 12, y: 40, width: 414, height: 48 });
    expect(chrome.content.y).toBe(40 + 48 + 8);
    expect(overlap(chrome.banner!, chrome.duoRail!)).toBe(false);
    expect(overlap(chrome.banner!, chrome.content)).toBe(false);
  });

  test("keyboard open: the accessory strip is reserved above the IME", () => {
    const chrome = deriveMirrorChrome(base({ keyboardReservedHeight: 300 }));
    expect(chrome.keysStrip).toEqual({ x: 0, y: 544 - 48, width: 712, height: 48 });
    expect(chrome.content.y + chrome.content.height).toBe(544 - 48 - 4);
    // The strip's pinned hide is the one keyboard control: no corner button
    // inside the accessory rect, and none folded into the bar either.
    expect(chrome.keyboardButton).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(false);
  });

  test("keys toggled on with the IME closed: the strip is the corner band", () => {
    const chrome = deriveMirrorChrome(base({ keysOpen: true }));
    expect(chrome.keysStrip).toEqual(chrome.bottomBand);
    expect(chrome.content.y + chrome.content.height).toBe(chrome.bottomBand.y - 4);
    expect(chrome.keyboardButton).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(false);
  });

  test("short landscape with room for the strip: exactly one keyboard control", () => {
    // 470 pt tall, IME 200: the strip fits (222 >= 60), so the bar and the
    // corner both stand down and the strip's pinned hide is the one control.
    const chrome = deriveMirrorChrome(
      base({
        window: { width: 840, height: 470 },
        safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
        keyboardReservedHeight: 200,
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 222, width: 840, height: 48 });
    expect(chrome.keyboardButton).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(false);
  });

  test("Duo standalone Keys: the strip docks at the bottom deck", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
        keysOpen: true,
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 1350 - 20 - 44, width: 900, height: 44 });
    expect(chrome.content.y + chrome.content.height).toBe(1350 - 20 - 44 - 4);
    expect(chrome.duoRailFitsHelp).toBe(true);
  });

  test("short landscape with an explicit strip: a real 48-high band", () => {
    const chrome = deriveMirrorChrome(
      base({
        window: { width: 840, height: 470 },
        safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
        keysOpen: true,
      }),
    );
    // The zero-height corner band cannot host the strip: it docks its own.
    expect(chrome.keysStrip).toEqual({ x: 0, y: 470 - 12 - 48, width: 840, height: 48 });
    expect(chrome.content.y + chrome.content.height).toBe(470 - 12 - 48 - 4);
    expect(chrome.keyboardButton).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(false);
  });

  test("Duo cramped by the IME: the rail budgets above the strip, never under it", () => {
    // 673x400 with a 180 pt IME: the strip docks at y=176 while the
    // unrestricted rail would run 72..330. The strip caps the rail budget.
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 673, height: 400 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(336, 400),
        keyboardReservedHeight: 180,
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 176, width: 673, height: 44 });
    expect(chrome.duoRail).toEqual({ x: 609, y: 72, width: 56, height: 92 });
    expect(overlap(chrome.duoRail!, chrome.keysStrip!)).toBe(false);
    expect(chrome.duoRail!.y + chrome.duoRail!.height).toBeLessThanOrEqual(176 - 4);
    expect(chrome.duoRailFitsHelp).toBe(false);
    expect(chrome.content.y + chrome.content.height).toBe(176 - 4);
  });

  test("Duo with the IME open: the strip docks above it, Help stays budgeted", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
        keyboardReservedHeight: 300,
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 1006, width: 900, height: 44 });
    expect(chrome.content.y + chrome.content.height).toBe(1006 - 4);
    expect(chrome.duoRailFitsHelp).toBe(true);
    expect(overlap(chrome.content, chrome.keysStrip!)).toBe(false);
  });

  test("Duo folded short: the rail clamps and Help folds into the overflow", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 673, height: 400 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(336, 400),
      }),
    );
    // The 400 pt fold still budgets 300 pt for the rail: Help fits.
    expect(chrome.duoRailFitsHelp).toBe(true);
    const cramped = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 673, height: 330 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(336, 330),
      }),
    );
    // Limit is min(330 - 20, 330) - 8 - 72 = 230: Help cannot fit.
    expect(cramped.duoRail!.height).toBe(230);
    expect(cramped.duoRailFitsHelp).toBe(false);
  });

  test("ultra-short landscape: the corner band collapses and Keyboard folds into the bar", () => {
    const chrome = deriveMirrorChrome(
      base({
        window: { width: 840, height: 360 },
        safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
      }),
    );
    expect(chrome.bottomBand.height).toBe(0);
    expect(chrome.content.y + chrome.content.height).toBe(360 - 12);
    expect(chrome.keyboardButton?.y).toBeGreaterThanOrEqual(chrome.topBar!.y);
    expect(chrome.keyboardButton!.y + chrome.keyboardButton!.height).toBeLessThanOrEqual(
      chrome.topBar!.y + chrome.topBar!.height,
    );
  });

  test("notice banner docks below the top bar and pushes the picture down", () => {
    const chrome = deriveMirrorChrome(base({ bannerHeight: 52 }));
    expect(chrome.banner).toEqual({ x: 12, y: 88, width: 688, height: 52 });
    expect(chrome.content.y).toBe(88 + 52 + 8);
    expect(overlap(chrome.banner!, chrome.topBar!)).toBe(false);
    expect(overlap(chrome.banner!, chrome.content)).toBe(false);
  });

  test("Fit fills the content rect edge-to-edge on the unfolded Galaxy", () => {
    const chrome = deriveMirrorChrome(base({ window: { width: 712, height: 844 } }));
    // A 16:9 Mac stream in the 712-wide slot is width-limited: Fit uses every
    // horizontal point the slot has.
    const scale = Math.min(chrome.content.width / 1512, chrome.content.height / 945);
    expect(1512 * scale).toBeCloseTo(chrome.content.width);
    expect(945 * scale).toBeLessThanOrEqual(chrome.content.height);
  });
});
