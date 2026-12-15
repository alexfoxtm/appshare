/**
 * Chrome geometry matrix from the Neon rail spec: one horizontal grammar for
 * Galaxy and iPad (top bar + bottom corner band), the right rail only for the
 * Duo, the banner and IME bands reserved before the picture, and the picture
 * slot never overlapping a control.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveMirrorChrome,
  duoRailSlots,
  duoRailStackHeight,
  mirrorChromeDevice,
  type MirrorChromeInput,
} from "./mirrorChrome.ts";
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

  test("iOS is the Duo with a vertical division or a reported Duo, the iPad otherwise", () => {
    expect(mirrorChromeDevice({ platform: "ios", hinge: null })).toBe("ipad");
    expect(mirrorChromeDevice({ platform: "ios", hinge: horizontalHinge(420, 820) })).toBe("ipad");
    expect(mirrorChromeDevice({ platform: "ios", hinge: verticalHinge(410, 1180) })).toBe("duo");
    // A Duo keeps its rail whatever the crease does: horizontal or folded away.
    expect(
      mirrorChromeDevice({ platform: "ios", hinge: horizontalHinge(420, 820), duo: true }),
    ).toBe("duo");
    expect(mirrorChromeDevice({ platform: "ios", hinge: null, duo: true })).toBe("duo");
    expect(mirrorChromeDevice({ platform: "android", hinge: null, duo: true })).toBe("galaxy");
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

  test("Duo portrait: flush full-height edge rail, picture full up to the rail", () => {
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
    // Flush with the right edge, top to bottom: no inset and no gap beside it.
    expect(chrome.duoRail).toEqual({ x: 844, y: 0, width: 56, height: 1350 });
    // The buttons start under the status pill row and stop at the safe bottom.
    expect(chrome.duoRailItems).toEqual({ x: 844, y: 72, width: 56, height: 1258 });
    // Across the crease, up to the rail: the Mac screen is not held to one half.
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 844, height: 1298 });
    expect(overlap(chrome.content, chrome.duoRail!)).toBe(false);
  });

  test("Duo landscape: the same flush edge rail, picture full up to the rail", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 1350, height: 900 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(671, 900),
      }),
    );
    expect(chrome.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(chrome.duoRailItems).toEqual({ x: 1294, y: 72, width: 56, height: 808 });
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 1294, height: 848 });
    expect(overlap(chrome.content, chrome.duoRail!)).toBe(false);
  });

  test("Duo notice banner stays left of the rail above the picture", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
        bannerHeight: 48,
      }),
    );
    expect(chrome.banner).toEqual({ x: 12, y: 40, width: 820, height: 48 });
    expect(chrome.content.y).toBe(40 + 48 + 8);
    expect(overlap(chrome.banner!, chrome.duoRail!)).toBe(false);
    expect(overlap(chrome.banner!, chrome.content)).toBe(false);
  });

  test("Duo with a horizontal crease or none: still the rail, no top bar, picture full", () => {
    for (const hinge of [horizontalHinge(667, 900), null]) {
      const chrome = deriveMirrorChrome(
        base({
          platform: "ios",
          duo: true,
          window: { width: 900, height: 1350 },
          safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
          hinge,
        }),
      );
      expect(chrome.device).toBe("duo");
      expect(chrome.topBar).toBeNull();
      expect(chrome.keyboardButton).toBeNull();
      expect(chrome.duoRail).toEqual({ x: 844, y: 0, width: 56, height: 1350 });
      // No tabletop split: the picture runs from the safe top to the safe bottom.
      expect(chrome.content).toEqual({ x: 0, y: 32, width: 844, height: 1298 });
    }
  });

  test("Duo key strip stops at the rail so the rail stays one column", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: null,
        keyboardReservedHeight: 400,
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 950 - 44, width: 844, height: 44 });
    expect(overlap(chrome.keysStrip!, chrome.duoRail!)).toBe(false);
    // The rail stops at the IME and keeps its Keyboard item just above it.
    expect(chrome.duoRail).toEqual({ x: 844, y: 0, width: 56, height: 950 });
    expect(chrome.duoRailItems).toEqual({ x: 844, y: 72, width: 56, height: 870 });
  });

  test("Duo rail covers the right safe inset so no gap shows at the edge", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window: { width: 1350, height: 900 },
        safeArea: { top: 32, bottom: 20, left: 44, right: 44 },
        hinge: null,
      }),
    );
    expect(chrome.duoRail).toEqual({ x: 1250, y: 0, width: 100, height: 900 });
    expect(chrome.duoRailItems).toEqual({ x: 1250, y: 72, width: 56, height: 808 });
    expect(chrome.content.x + chrome.content.width).toBe(1250);
  });

  test("keyboard open: the accessory strip is reserved above the IME", () => {
    const chrome = deriveMirrorChrome(base({ keyboardReservedHeight: 300 }));
    expect(chrome.keysStrip).toEqual({ x: 0, y: 544 - 48, width: 712, height: 48 });
    expect(chrome.content.y + chrome.content.height).toBe(544 - 48 - 4);
    // The strip's pinned hide button is the one Hide action: no corner copy.
    expect(chrome.keyboardButton).toBeNull();
  });

  test("keys toggled on with the IME closed: the strip is the corner band", () => {
    const chrome = deriveMirrorChrome(base({ keysOpen: true }));
    expect(chrome.keysStrip).toEqual(chrome.bottomBand);
    expect(chrome.content.y + chrome.content.height).toBe(chrome.bottomBand.y - 4);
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

describe("iPad grammar (rail spec §3.1–§3.2, §7)", () => {
  const ipad = (
    window: { width: number; height: number },
    safeArea: MirrorChromeInput["safeArea"],
  ) => deriveMirrorChrome(base({ platform: "ios", window, safeArea, hinge: null }));

  test.each([
    {
      name: "portrait 820x1180",
      window: { width: 820, height: 1180 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      topBar: { x: 0, y: 28, width: 820, height: 52 },
      bottomBand: { x: 0, y: 1108, width: 820, height: 52 },
      keyboardButton: { x: 760, y: 1112, width: 44, height: 44 },
      content: { x: 0, y: 84, width: 820, height: 1020 },
    },
    {
      name: "landscape 1180x820",
      window: { width: 1180, height: 820 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      topBar: { x: 0, y: 28, width: 1180, height: 52 },
      bottomBand: { x: 0, y: 748, width: 1180, height: 52 },
      keyboardButton: { x: 1120, y: 752, width: 44, height: 44 },
      content: { x: 0, y: 84, width: 1180, height: 660 },
    },
    {
      name: "Split View-ish narrow 507x1024",
      window: { width: 507, height: 1024 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      topBar: { x: 0, y: 28, width: 507, height: 52 },
      bottomBand: { x: 0, y: 952, width: 507, height: 52 },
      keyboardButton: { x: 447, y: 956, width: 44, height: 44 },
      content: { x: 0, y: 84, width: 507, height: 864 },
    },
    {
      name: "Stage Manager-ish 900x680 (safeTop 0 still clears the pill)",
      window: { width: 900, height: 680 },
      safeArea: { top: 0, bottom: 8, left: 0, right: 0 },
      topBar: { x: 0, y: 28, width: 900, height: 52 },
      bottomBand: { x: 0, y: 620, width: 900, height: 52 },
      keyboardButton: { x: 840, y: 624, width: 44, height: 44 },
      content: { x: 0, y: 84, width: 900, height: 532 },
    },
  ])(
    "$name: 52 pt bar at max(safeTop, 24) + 4, 44 pt buttons in a 52 pt band, picture strictly between",
    ({ window, safeArea, topBar, bottomBand, keyboardButton, content }) => {
      const chrome = ipad(window, safeArea);
      expect(chrome.device).toBe("ipad");
      expect(chrome.vertical).toBe(false);
      expect(chrome.duoRail).toBeNull();
      // Reserved bands: exact rects, never a right rail on iPad.
      expect(chrome.topBar).toEqual(topBar);
      expect(chrome.topBar!.y).toBe(Math.max(safeArea.top, 24) + 4);
      expect(chrome.bottomBand).toEqual(bottomBand);
      expect(chrome.bottomBand.y + chrome.bottomBand.height).toBe(
        window.height - Math.max(safeArea.bottom, 8),
      );
      // 44 pt corner button sits inside the 52 pt band and clears the home indicator.
      expect(chrome.keyboardButton).toEqual(keyboardButton);
      expect(chrome.keyboardButton!.width).toBe(44);
      expect(chrome.keyboardButton!.height).toBe(44);
      expect(chrome.keyboardButton!.y).toBeGreaterThanOrEqual(chrome.bottomBand.y);
      expect(chrome.keyboardButton!.y + chrome.keyboardButton!.height).toBeLessThanOrEqual(
        chrome.bottomBand.y + chrome.bottomBand.height,
      );
      expect(chrome.keyboardButton!.y + chrome.keyboardButton!.height).toBeLessThanOrEqual(
        window.height - safeArea.bottom,
      );
      // Content strictly between the bar and the band: 4 pt gaps, full safe width.
      expect(chrome.content).toEqual(content);
      expect(chrome.content.y).toBe(chrome.topBar!.y + chrome.topBar!.height + 4);
      expect(chrome.content.y + chrome.content.height).toBe(chrome.bottomBand.y - 4);
      expect(chrome.content.width).toBe(window.width - safeArea.left - safeArea.right);
      // Zero overlap between the picture and any reserved chrome.
      expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
      expect(overlap(chrome.content, chrome.bottomBand)).toBe(false);
      expect(overlap(chrome.content, chrome.keyboardButton!)).toBe(false);
      // Fit fills edge to edge: a 16:10 Mac stream scaled maximally into the
      // slot touches the slot on its limiting axis without overflowing it.
      const scale = Math.min(chrome.content.width / 1512, chrome.content.height / 945);
      const fittedWidth = 1512 * scale;
      const fittedHeight = 945 * scale;
      expect(fittedWidth).toBeLessThanOrEqual(chrome.content.width + 0.001);
      expect(fittedHeight).toBeLessThanOrEqual(chrome.content.height + 0.001);
      expect(
        Math.abs(fittedWidth - chrome.content.width) < 0.005 ||
          Math.abs(fittedHeight - chrome.content.height) < 0.005,
      ).toBe(true);
    },
  );

  test("short Stage Manager window (H < 480): band collapses, Keyboard folds into the bar", () => {
    const window = { width: 700, height: 430 };
    const safeArea = { top: 0, bottom: 8, left: 0, right: 0 };
    const chrome = ipad(window, safeArea);
    expect(chrome.device).toBe("ipad");
    expect(chrome.topBar).toEqual({ x: 0, y: 28, width: 700, height: 52 });
    expect(chrome.bottomBand).toEqual({ x: 0, y: 422, width: 700, height: 0 });
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.keyboardButton).toEqual({ x: 544, y: 32, width: 44, height: 44 });
    expect(chrome.keyboardButton!.y).toBeGreaterThanOrEqual(chrome.topBar!.y);
    expect(chrome.keyboardButton!.y + chrome.keyboardButton!.height).toBeLessThanOrEqual(
      chrome.topBar!.y + chrome.topBar!.height,
    );
    expect(chrome.content).toEqual({ x: 0, y: 84, width: 700, height: 338 });
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
  });
});

describe("Duo rail slots (Astra review: Direct Touch, Help, More; Keyboard stays)", () => {
  const items = { x: 844, y: 72, width: 56, height: 1258 };

  test("orders Display, Direct Touch, Help, More and pins Keyboard to the bottom", () => {
    const slots = duoRailSlots(items, { inputMode: true, help: true, keyboard: true });
    // Disconnect at 72, a divider at 120 with a gap each side, then 48 pt steps.
    expect(slots.display).toEqual({ x: 850, y: 125, width: 44, height: 44 });
    expect(slots.inputMode).toEqual({ x: 850, y: 173, width: 44, height: 44 });
    expect(slots.help).toEqual({ x: 850, y: 221, width: 44, height: 44 });
    expect(slots.overflow).toEqual({ x: 850, y: 269, width: 44, height: 44 });
    expect(slots.keyboard).toEqual({ x: 850, y: 72 + 1258 - 44, width: 44, height: 44 });
  });

  test("More moves up when Help folds into it", () => {
    const slots = duoRailSlots(items, { inputMode: true, help: false, keyboard: false });
    expect(slots.help).toBeNull();
    expect(slots.overflow.y).toBe(221);
    expect(slots.keyboard).toBeNull();
  });

  test("upper slots follow the rail's scroll and stay inside the visible column", () => {
    // A cramped column: 200 pt tall, Keyboard pinned at y228, so the scrolled
    // part ends at 219 (gap, divider, gap above Keyboard).
    const cramped = { x: 844, y: 72, width: 56, height: 200 };
    const options = { inputMode: true, help: true, keyboard: true };
    const unscrolled = duoRailSlots(cramped, options);
    expect(unscrolled.display.y).toBe(125);
    expect(unscrolled.inputMode!.y).toBe(173);
    // Help and More sit below the fold: clamped to the last visible slot.
    expect(unscrolled.help!.y).toBe(175);
    expect(unscrolled.overflow.y).toBe(175);
    const scrolled = duoRailSlots(cramped, options, 100);
    // Display scrolled past the top: clamped to the column's top.
    expect(scrolled.display.y).toBe(72);
    expect(scrolled.inputMode!.y).toBe(73);
    expect(scrolled.help!.y).toBe(121);
    expect(scrolled.overflow.y).toBe(169);
    // Keyboard is pinned and never scrolls.
    expect(scrolled.keyboard).toEqual(unscrolled.keyboard);
    expect(scrolled.keyboard!.y).toBe(228);
    // An overscroll bounce above the top counts as no scroll.
    expect(duoRailSlots(cramped, options, -30)).toEqual(unscrolled);
  });

  test("the stack height counts every drawn item", () => {
    expect(duoRailStackHeight({ inputMode: true, help: true, keyboard: true })).toBe(
      5 * 44 + 5 * 4 + 1 + 4 + 1 + 4 + 44,
    );
    expect(duoRailStackHeight({ inputMode: false, help: false, keyboard: false })).toBe(
      3 * 44 + 3 * 4 + 1,
    );
  });
});
