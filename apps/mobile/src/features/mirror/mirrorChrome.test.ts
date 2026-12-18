/**
 * Chrome geometry matrix from the Neon rail spec: one horizontal grammar for
 * Galaxy and iPad (top bar + bottom corner band), the right rail only for the
 * Duo, the banner and IME bands reserved before the picture, and the picture
 * slot never overlapping a control.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveChooserPadding,
  deriveChooserSlot,
  deriveMatchRequestRect,
  deriveMirrorChrome,
  duoRailSlots,
  duoRailStackHeight,
  matchRequestSize,
  mirrorBarPlacement,
  mirrorChromeDevice,
  mirrorHingeOpening,
  mirrorTopBarFit,
  mirrorTopBarRow,
  restingChromeInput,
  type MirrorChromeInput,
} from "./mirrorChrome.ts";
import type { MirrorHinge, MirrorRect } from "./mirrorLayout.ts";

const overlap = (a: MirrorRect, b: MirrorRect): boolean =>
  a.width > 0 &&
  a.height > 0 &&
  b.width > 0 &&
  b.height > 0 &&
  a.x < b.x + b.width &&
  b.x < a.x + a.width &&
  a.y < b.y + b.height &&
  b.y < a.y + a.height;

/** The picture as Fit draws it: maximal, aspect-preserving, centred in the slot. */
const fitted = (pane: MirrorRect, picture: { width: number; height: number }): MirrorRect => {
  const scale = Math.min(pane.width / picture.width, pane.height / picture.height);
  const width = picture.width * scale;
  const height = picture.height * scale;
  return {
    x: pane.x + (pane.width - width) / 2,
    y: pane.y + (pane.height - height) / 2,
    width,
    height,
  };
};

/** The conservative Mac Dock zone mirrorLayout keeps every control off. */
const dockZone = (picture: MirrorRect): MirrorRect => {
  const width = picture.width * 0.4;
  const height = picture.height * 0.08;
  return {
    x: picture.x + (picture.width - width) / 2,
    y: picture.y + picture.height - height,
    width,
    height,
  };
};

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

describe("session controls: the side bar only on an open Duo held sideways", () => {
  const sideways = { width: 951, height: 669 };
  const upright = { width: 669, height: 951 };
  const square = { width: 700, height: 700 };
  const at = (
    verticalBarEdge: "none" | "left" | "right",
    hinge: "open" | "flat" | "unknown",
    surface: { width: number; height: number },
  ) => mirrorBarPlacement({ verticalBarEdge, hinge, surface });

  test("sideways, an open hinge and a left or right edge choose the side bar", () => {
    for (const edge of ["left", "right"] as const) {
      expect(at(edge, "open", sideways), edge).toBe("verticalBar");
    }
  });

  test("upright, square, flat, unknown and missing edge stay horizontal", () => {
    expect(at("right", "open", upright)).toBe("topStrip");
    expect(at("right", "open", square)).toBe("topStrip");
    expect(at("right", "flat", sideways)).toBe("topStrip");
    expect(at("right", "unknown", sideways)).toBe("topStrip");
    expect(at("none", "open", sideways)).toBe("topStrip");
  });

  test("the hinge signal folds into open, flat or unknown", () => {
    expect(mirrorHingeOpening({ hinge: verticalHinge(446, 1350), hasHinge: true })).toBe("open");
    expect(
      mirrorHingeOpening({
        hinge: { ...verticalHinge(446, 1350), bent: false },
        hasHinge: true,
      }),
    ).toBe("flat");
    expect(mirrorHingeOpening({ hinge: null, hasHinge: false })).toBe("unknown");
    expect(mirrorHingeOpening({ hinge: null, hasHinge: true, verticalBarEdge: "right" })).toBe(
      "open",
    );
    expect(mirrorHingeOpening({ hinge: null, hasHinge: true, verticalBarEdge: "none" })).toBe(
      "flat",
    );
  });
});

describe("reserved bands and picture slot", () => {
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

  test("Duo portrait (upright inner display): the horizontal strip, no rail", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 900, height: 1350 },
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(446, 1350),
      }),
    );
    expect(chrome.device).toBe("duo");
    expect(chrome.vertical).toBe(false);
    expect(chrome.duoRail).toBeNull();
    // The strip clears the safe top and the picture starts under it.
    expect(chrome.topBar).toEqual({ x: 0, y: 36, width: 900, height: 52 });
    expect(chrome.content.y).toBe(92);
    expect(chrome.content.width).toBe(900);
  });

  test("Duo landscape: the same flush edge rail, picture full up to the rail", () => {
    const window = { width: 1350, height: 900 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window,
        safeArea,
        hinge: verticalHinge(671, 900),
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
        },
      }),
    );
    expect(chrome.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(chrome.duoRailItems).toEqual({ x: 1294, y: 32, width: 56, height: 848 });
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 1294, height: 848 });
    expect(overlap(chrome.content, chrome.duoRail!)).toBe(false);
  });

  test("Duo upright with a vertical crease: the horizontal strip, no rail", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: verticalHinge(446, 1350),
        // Even with the system's side bar reported, an upright surface keeps
        // the strip: the picture is not wider than it is tall.
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
        },
      }),
    );
    expect(chrome.device).toBe("duo");
    expect(chrome.vertical).toBe(false);
    expect(chrome.topBar).not.toBeNull();
    expect(chrome.duoRail).toBeNull();
  });

  test("Duo landscape, horizontal crease at 420: split picture stops above it, merged spans", () => {
    const window = { width: 900, height: 840 };
    const safeArea = { top: 24, bottom: 20, left: 0, right: 0 };
    const metrics = {
      ...window,
      safeArea,
      hasHinge: true,
      horizontalSizeClass: "regular" as const,
      verticalBarEdge: "right" as const,
    };
    // Split on (the stage passes the hinge in the laptop posture): the picture
    // keeps to the upper pane and never crosses the crease.
    const split = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: horizontalHinge(420, 900),
        metrics,
      }),
    );
    expect(split.device).toBe("duo");
    expect(split.vertical).toBe(true);
    expect(split.content).toEqual({ x: 0, y: 24, width: 844, height: 388 });
    expect(split.content.y + split.content.height).toBe(420 - 8);
    // Split off (no hinge passed): one picture spans the fold to the safe floor.
    const merged = deriveMirrorChrome(
      base({ platform: "ios", duo: true, window, safeArea, hinge: null, metrics }),
    );
    expect(merged.content).toEqual({ x: 0, y: 24, width: 844, height: 796 });
    expect(merged.content.y + merged.content.height).toBe(840 - 20);
  });

  test("Duo key strip stops at the rail so the rail stays one column", () => {
    const window = { width: 1350, height: 900 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: null,
        keyboardReservedHeight: 400,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
        },
      }),
    );
    expect(chrome.keysStrip).toEqual({ x: 0, y: 500 - 44, width: 1294, height: 44 });
    expect(overlap(chrome.keysStrip!, chrome.duoRail!)).toBe(false);
    // The panel extends behind the IME and keeps its Keyboard item just above it.
    expect(chrome.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(chrome.duoRailItems).toEqual({ x: 1294, y: 32, width: 56, height: 468 });
  });

  test("Duo right band: one width, the bar limits only move targets inside it", () => {
    const metrics = {
      width: 1350,
      height: 900,
      safeArea: { top: 32, bottom: 20, left: 44, right: 44 },
      hasHinge: true,
      horizontalSizeClass: "regular" as const,
      verticalBarEdge: "right" as const,
    };
    const pending = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window: { width: 1350, height: 900 },
        safeArea: metrics.safeArea,
        hinge: null,
        metrics,
      }),
    );
    // No bar report yet: R = max(56, 44) is one flush band (1350 - 56 = 1294).
    // The bar's own limits only move the targets inside that panel, and none
    // are reported here.
    expect(pending.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(pending.duoRailItems).toEqual({ x: 1294, y: 32, width: 56, height: 848 });
    expect(pending.content.x + pending.content.width).toBe(1294);

    const confirmed = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window: { width: 1350, height: 900 },
        safeArea: metrics.safeArea,
        hinge: null,
        metrics: {
          ...metrics,
          rightBarInsets: { top: 60, bottom: 20, left: 0, right: 0 },
        },
      }),
    );
    // Confirmed bar: the band is reclaimed once, still the 56 pt design
    // column (44 is narrower), and the axis is W - R/2.
    expect(confirmed.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(confirmed.duoRailItems).toEqual({ x: 1294, y: 60, width: 56, height: 820 });
    expect(confirmed.duoRailLayout!.axisX).toBe(1322);
    expect(confirmed.content.x + confirmed.content.width).toBe(1294);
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
});

/**
 * The Galaxy grammar (rail spec §2.1, §3.2, §7): Android is always the Galaxy
 * chrome. Folded cover and unfolded flat keep the horizontal top bar and
 * justified bottom band; the right column is the Duo's alone. A bent fold
 * splits the window into pages (below).
 */
describe("Galaxy grammar (rail spec §2.1, §3.2, §7): exact-rect posture fixtures", () => {
  type GalaxyFixture = {
    readonly name: string;
    readonly window: { readonly width: number; readonly height: number };
    readonly safeArea: MirrorChromeInput["safeArea"];
    readonly hinge: MirrorHinge | null;
    readonly topBar: MirrorRect;
    readonly bottomBand: MirrorRect;
    readonly keyboardButton: MirrorRect;
    readonly keyboardInTopBar: boolean;
    readonly content: MirrorRect;
  };

  test.each<GalaxyFixture>([
    {
      name: "folded cover portrait 360x840",
      window: { width: 360, height: 840 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      hinge: null,
      topBar: { x: 0, y: 24, width: 360, height: 56 },
      bottomBand: { x: 0, y: 768, width: 360, height: 56 },
      keyboardButton: { x: 300, y: 772, width: 48, height: 48 },
      keyboardInTopBar: false,
      content: { x: 0, y: 84, width: 360, height: 680 },
    },
    {
      name: "folded cover landscape 840x360 (band collapses)",
      window: { width: 840, height: 360 },
      safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
      hinge: null,
      topBar: { x: 0, y: 0, width: 840, height: 56 },
      bottomBand: { x: 0, y: 348, width: 840, height: 0 },
      keyboardButton: { x: 676, y: 4, width: 48, height: 48 },
      keyboardInTopBar: true,
      content: { x: 0, y: 60, width: 840, height: 288 },
    },
    {
      name: "unfolded portrait 712x844",
      window: { width: 712, height: 844 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      hinge: null,
      topBar: { x: 0, y: 24, width: 712, height: 56 },
      bottomBand: { x: 0, y: 772, width: 712, height: 56 },
      keyboardButton: { x: 652, y: 776, width: 48, height: 48 },
      keyboardInTopBar: false,
      content: { x: 0, y: 84, width: 712, height: 684 },
    },
    {
      name: "unfolded landscape 844x712",
      window: { width: 844, height: 712 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      hinge: null,
      topBar: { x: 0, y: 24, width: 844, height: 56 },
      bottomBand: { x: 0, y: 640, width: 844, height: 56 },
      keyboardButton: { x: 784, y: 644, width: 48, height: 48 },
      keyboardInTopBar: false,
      content: { x: 0, y: 84, width: 844, height: 552 },
    },
  ])("$name: horizontal top bar, justified bottom, picture between", (fixture) => {
    const chrome = deriveMirrorChrome(
      base({ window: fixture.window, safeArea: fixture.safeArea, hinge: fixture.hinge }),
    );
    // The Galaxy grammar is the horizontal one in every posture: never the
    // Duo's right column, never a vertical rail.
    expect(chrome.device).toBe("galaxy");
    expect(chrome.vertical).toBe(false);
    expect(chrome.duoRail).toBeNull();
    expect(chrome.duoRailItems).toBeNull();
    // Exact reserved bands (§3.2.1, §3.2.3): the top bar, the bottom band
    // justified to the safe edge, and the round button inside one of them.
    expect(chrome.topBar).toEqual(fixture.topBar);
    expect(chrome.bottomBand).toEqual(fixture.bottomBand);
    expect(chrome.bottomBand.y + chrome.bottomBand.height).toBe(
      fixture.window.height - Math.max(fixture.safeArea.bottom, 8),
    );
    expect(chrome.keyboardButton).toEqual(fixture.keyboardButton);
    expect(chrome.keyboardInTopBar).toBe(fixture.keyboardInTopBar);
    expect(chrome.keysStrip).toBeNull();
    expect(chrome.clipboardButton).toBeNull();
    // The picture is the remainder (§3.2.5): full safe width, strictly below
    // the bar and above the bottom reservation.
    expect(chrome.content).toEqual(fixture.content);
    expect(chrome.content.x).toBe(fixture.safeArea.left);
    expect(chrome.content.width).toBe(
      fixture.window.width - fixture.safeArea.left - fixture.safeArea.right,
    );
    expect(chrome.content.y).toBe(fixture.topBar.y + fixture.topBar.height + 4);
    for (const band of [chrome.topBar!, chrome.bottomBand, chrome.keyboardButton!]) {
      expect(overlap(chrome.content, band)).toBe(false);
    }
    // Fit fills the slot: a 16:9 Mac stream touches its limiting axis.
    const fit = fitted(chrome.content, { width: 1512, height: 945 });
    expect(fit.width).toBeLessThanOrEqual(chrome.content.width + 0.001);
    expect(fit.height).toBeLessThanOrEqual(chrome.content.height + 0.001);
    expect(
      Math.abs(fit.width - chrome.content.width) < 0.005 ||
        Math.abs(fit.height - chrome.content.height) < 0.005,
    ).toBe(true);
    // The Mac Dock lives inside the picture: no chrome surface may touch it
    // (§2.2.4, §8.1), and Fill/zoom never moves the reserved bands.
    const dock = dockZone(fit);
    for (const band of [chrome.topBar!, chrome.bottomBand, chrome.keyboardButton!]) {
      expect(overlap(dock, band)).toBe(false);
    }
    expect(chrome.fold).toBeNull();
  });

  test("keys toggled on in the collapsed folded landscape keep a real row", () => {
    const chrome = deriveMirrorChrome(
      base({
        window: { width: 840, height: 360 },
        safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
        keysOpen: true,
      }),
    );
    // §7: the band collapses only while the Keys row is closed; the row the
    // person asked for is never drawn as a zero-height strip.
    expect(chrome.bottomBand).toEqual({ x: 0, y: 348, width: 840, height: 0 });
    expect(chrome.keysStrip).toEqual({ x: 0, y: 300, width: 840, height: 48 });
    expect(chrome.content.y + chrome.content.height).toBe(300 - 4);
    expect(overlap(chrome.keysStrip!, chrome.topBar!)).toBe(false);
  });
});

/**
 * A bent Galaxy fold is two pages (Samsung Flex guidance): the stream alone on one, the bar,
 * corner button and key row on the other, and nothing within 8 dp of the crease.
 */
describe("Galaxy fold pages", () => {
  const crease = (hinge: MirrorHinge): MirrorRect => ({
    x: hinge.rect.x - 8,
    y: hinge.rect.y - 8,
    width: hinge.rect.width + 16,
    height: hinge.rect.height + 16,
  });
  const drawn = (chrome: ReturnType<typeof deriveMirrorChrome>): MirrorRect[] =>
    [chrome.content, chrome.topBar, chrome.keyboardButton, chrome.keysStrip].filter(
      (rect): rect is MirrorRect => rect !== null,
    );

  test("Flex: the stream takes the top page, the bar docks below the crease", () => {
    const hinge = horizontalHinge(420, 712);
    const chrome = deriveMirrorChrome(base({ hinge }));
    expect(chrome.content).toEqual({ x: 0, y: 24, width: 712, height: 388 });
    // The deck's own top pad: the Display card's deck plan lines up under the bar.
    expect(chrome.topBar).toEqual({ x: 0, y: 448, width: 712, height: 56 });
    expect(chrome.keyboardButton).toEqual({ x: 652, y: 776, width: 48, height: 48 });
    expect(chrome.fold).toEqual({
      posture: "flex",
      picturePage: chrome.content,
      controlsPage: { x: 0, y: 436, width: 712, height: 392 },
      glass: { x: 0, y: 0, width: 712, height: 412 },
    });
    for (const rect of drawn(chrome)) expect(overlap(rect, crease(hinge))).toBe(false);
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
  });

  test("Flex with the IME under the bar keeps the dock; one over it falls back", () => {
    const hinge = horizontalHinge(420, 712);
    const docked = deriveMirrorChrome(base({ hinge, keyboardReservedHeight: 300 }));
    expect(docked.fold?.posture).toBe("flex");
    expect(docked.topBar).toEqual({ x: 0, y: 448, width: 712, height: 56 });
    // No room for the key row between the bar and the IME: the bar owns Keyboard.
    expect(docked.keysStrip).toBeNull();
    expect(docked.keyboardInTopBar).toBe(true);
    expect(docked.content).toEqual({ x: 0, y: 24, width: 712, height: 388 });

    // The IME reaches the bar: the flat grammar keeps the bar in view above the crease.
    const covered = deriveMirrorChrome(base({ hinge, keyboardReservedHeight: 400 }));
    expect(covered.fold).toBeNull();
    expect(covered.topBar).toEqual({ x: 0, y: 24, width: 712, height: 56 });
    expect(covered.content).toEqual({ x: 0, y: 84, width: 712, height: 328 });
  });

  test("book: the controls take one page, the stream the other", () => {
    const hinge = verticalHinge(356, 844);
    const chrome = deriveMirrorChrome(base({ hinge }));
    expect(chrome.vertical).toBe(false);
    expect(chrome.duoRail).toBeNull();
    // A centred crease gives the controls the left page, as the layout's book card does.
    expect(chrome.topBar).toEqual({ x: 0, y: 24, width: 348, height: 56 });
    expect(chrome.keyboardButton).toEqual({ x: 288, y: 776, width: 48, height: 48 });
    expect(chrome.topBarHelp).toBe(false);
    expect(chrome.content).toEqual({ x: 372, y: 24, width: 340, height: 804 });
    expect(chrome.fold).toEqual({
      posture: "book",
      picturePage: chrome.content,
      controlsPage: { x: 0, y: 24, width: 348, height: 804 },
      glass: { x: 372, y: 0, width: 340, height: 844 },
    });
    for (const rect of drawn(chrome)) expect(overlap(rect, crease(hinge))).toBe(false);
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
  });

  test("an unbent fold and the iOS grammar never split", () => {
    const flat: MirrorHinge = { ...horizontalHinge(420, 712), bent: false };
    expect(deriveMirrorChrome(base({ hinge: flat })).fold).toBeNull();
    expect(
      deriveMirrorChrome(base({ platform: "ios", hinge: horizontalHinge(420, 712) })).fold,
    ).toBeNull();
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

  test("short landscape with Keys open: the collapsed band still reserves the 44 pt strip", () => {
    const window = { width: 900, height: 430 };
    const safeArea = { top: 0, bottom: 8, left: 0, right: 0 };
    const chrome = deriveMirrorChrome(
      base({ platform: "ios", window, safeArea, hinge: null, keysOpen: true }),
    );
    expect(chrome.device).toBe("ipad");
    // The corner band is gone, but the Keys row the person asked for is real:
    // it keeps the platform's 44 pt height at the bottom instead of drawing 0.
    expect(chrome.bottomBand).toEqual({ x: 0, y: 422, width: 900, height: 0 });
    expect(chrome.keysStrip).toEqual({ x: 0, y: 430 - 8 - 44, width: 900, height: 44 });
    // The picture is reserved above the strip, never under it.
    expect(chrome.content.y + chrome.content.height).toBe(chrome.keysStrip!.y - 4);
    expect(overlap(chrome.content, chrome.keysStrip!)).toBe(false);
    expect(overlap(chrome.keysStrip!, chrome.topBar!)).toBe(false);
    // The strip's pinned close button owns the action.
    expect(chrome.keyboardButton).toBeNull();
  });
});

describe("iPhone grammar (Astra review: the horizontal Neon bar in both orientations)", () => {
  const iphone = (overrides: Partial<MirrorChromeInput> = {}) =>
    deriveMirrorChrome(
      base({
        platform: "ios",
        iphone: true,
        hinge: null,
        ...overrides,
      }),
    );
  /** Exactly one surface owns the Keyboard action at a time. */
  const keyboardOwners = (chrome: ReturnType<typeof deriveMirrorChrome>): number =>
    (chrome.keysStrip === null ? 0 : 1) + (chrome.keyboardButton === null ? 0 : 1);

  test("portrait -> landscape -> IME -> hide: exact picture bounds, one keyboard owner", () => {
    const portrait = iphone({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
    });
    // The ordinary iPhone is the horizontal grammar in portrait too: no rail.
    expect(portrait.device).toBe("iphone");
    expect(portrait.vertical).toBe(false);
    expect(portrait.duoRail).toBeNull();
    expect(portrait.duoRailItems).toBeNull();
    expect(portrait.topBar).toEqual({ x: 0, y: 63, width: 393, height: 52 });
    expect(portrait.bottomBand).toEqual({ x: 0, y: 766, width: 393, height: 52 });
    expect(portrait.content).toEqual({ x: 0, y: 119, width: 393, height: 643 });
    expect(portrait.keyboardButton).toEqual({ x: 333, y: 770, width: 44, height: 44 });
    expect(portrait.keyboardInTopBar).toBe(false);
    expect(keyboardOwners(portrait)).toBe(1);

    // Landscape is the same bar 4 pt under the real safe top: no iPad pill
    // reservation, and the side cutouts come out of the width.
    const landscape = iphone({
      window: { width: 852, height: 393 },
      safeArea: { top: 0, bottom: 21, left: 59, right: 59 },
    });
    expect(landscape.topBar).toEqual({ x: 59, y: 4, width: 734, height: 52 });
    expect(landscape.bottomBand).toEqual({ x: 59, y: 372, width: 734, height: 0 });
    expect(landscape.content).toEqual({ x: 59, y: 60, width: 734, height: 312 });
    // The collapsed band folds Keyboard into the bar, on the same 48 pt grid.
    expect(landscape.keyboardInTopBar).toBe(true);
    expect(landscape.keyboardButton).toEqual({ x: 637, y: 8, width: 44, height: 44 });
    expect(keyboardOwners(landscape)).toBe(1);

    const typing = iphone({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      keyboardReservedHeight: 336,
    });
    // The strip docks above the IME and owns the one Hide action; the picture
    // ends 4 pt above it.
    expect(typing.keysStrip).toEqual({ x: 0, y: 472, width: 393, height: 44 });
    expect(typing.keyboardButton).toBeNull();
    expect(typing.content).toEqual({ x: 0, y: 119, width: 393, height: 349 });
    expect(keyboardOwners(typing)).toBe(1);

    const hidden = iphone({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
    });
    expect(hidden.content).toEqual(portrait.content);
    expect(hidden.keyboardButton).toEqual(portrait.keyboardButton);
    expect(keyboardOwners(hidden)).toBe(1);

    // A narrow bar folds Help into More first, Input into the menu second.
    const narrow = iphone({
      window: { width: 280, height: 568 },
      safeArea: { top: 20, bottom: 0, left: 0, right: 0 },
    });
    expect(narrow.topBarHelp).toBe(false);
    expect(narrow.topBarInput).toBe(false);
    const roomy = iphone({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
    });
    expect(roomy.topBarHelp).toBe(true);
    expect(roomy.topBarInput).toBe(true);
  });
});

describe("windowed iPad session chrome (window buttons on the leading edge only)", () => {
  const ipad = (
    window: { width: number; height: number },
    safeArea: MirrorChromeInput["safeArea"],
    windowed: boolean,
    microphone = false,
  ) =>
    deriveMirrorChrome(
      base({ platform: "ios", window, safeArea, hinge: null, windowed, microphone }),
    );

  test("full screen keeps the plain safe area and its regular row", () => {
    const safeArea = { top: 24, bottom: 20, left: 0, right: 0 };
    const chrome = ipad({ width: 1024, height: 1366 }, safeArea, false);
    expect(chrome.topBar).toEqual({ x: 0, y: 28, width: 1024, height: 52 });
    expect(chrome.topBarScoped).toBe(false);
    // Scoping the session bar never moves the picture.
    expect(chrome.content.x).toBe(safeArea.left);
  });

  test.each([
    { name: "Slide Over 320x1366", window: { width: 320, height: 1366 } },
    { name: "one-third Split View 507x1024", window: { width: 507, height: 1024 } },
    { name: "wide window 820x1180", window: { width: 820, height: 1180 } },
  ])("$name: 64 pt leading, 12 pt trailing, never both sides", ({ window }) => {
    const chrome = ipad(window, { top: 24, bottom: 20, left: 0, right: 0 }, true);
    expect(chrome.topBarScoped).toBe(true);
    expect(chrome.topBar!.x).toBe(64);
    expect(chrome.topBar!.x + chrome.topBar!.width).toBe(window.width - 12);
    expect(chrome.topBar!.width).toBe(window.width - 64 - 12);
  });

  test("a short window folds Input into More and keeps the drawn row inside the bar", () => {
    const window = { width: 320, height: 430 };
    const chrome = ipad(window, { top: 0, bottom: 8, left: 0, right: 0 }, true, true);
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.topBarHelp).toBe(false);
    // Disconnect, the pill, the microphone, Input, Keyboard and More do not fit;
    // Input folds into More before Keyboard takes its slot.
    expect(chrome.topBarInput).toBe(false);
    const row = mirrorTopBarRow({
      width: chrome.topBar!.width,
      inset: 0,
      round: 44,
      gap: 4,
      pillFixed: 68,
      nameMin: 64,
      microphone: true,
      input: true,
      keyboard: true,
      help: false,
    });
    expect(row.compact).toBe(true);
    expect(row.input).toBe(false);
    // Four round targets after Input folds, the 52 pt drawn pill and five gaps.
    expect(row.width).toBe(4 * 44 + 52 + 5 * 2);
    expect(row.width).toBeLessThanOrEqual(chrome.topBar!.width);
    expect(chrome.topBar!.x + chrome.topBar!.width).toBe(window.width - 12);
  });

  test("a 356 pt window folds Input: the drawn row is 284 pt in a 280 pt bar", () => {
    const window = { width: 356, height: 430 };
    const chrome = ipad(window, { top: 0, bottom: 8, left: 0, right: 0 }, true, true);
    expect(chrome.topBar!.width).toBe(280);
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.topBarHelp).toBe(false);
    // Disconnect, the 52 pt pill, the microphone, Input, Keyboard and More:
    // five round targets and six 2 pt gaps. This is 4 pt past the bar, so
    // keeping Input (which fits if the pill is estimated at 44) is wrong.
    const withInput = 5 * 44 + 52 + 6 * 2;
    expect(withInput).toBe(284);
    expect(withInput).toBeGreaterThan(chrome.topBar!.width);
    expect(chrome.topBarInput).toBe(false);
    const row = mirrorTopBarRow({
      width: chrome.topBar!.width,
      inset: 0,
      round: 44,
      gap: 4,
      pillFixed: 68,
      nameMin: 64,
      microphone: true,
      input: true,
      keyboard: true,
      help: false,
    });
    expect(row.compact).toBe(true);
    expect(row.input).toBe(false);
    expect(row.width).toBe(4 * 44 + 52 + 5 * 2);
    expect(row.width).toBeLessThanOrEqual(chrome.topBar!.width);
  });

  test("Input keeps its slot exactly when the compact row fits the bar", () => {
    const at = (width: number, microphone = false) =>
      ipad({ width, height: 430 }, { top: 0, bottom: 8, left: 0, right: 0 }, true, microphone);
    // No microphone: Help is in the bar from 360, where the row with Input is
    // exactly 284 pt. The old 56 pt pill measured 288 and wrongly folded it.
    expect(at(360).topBarInput).toBe(true);
    expect(at(363).topBarInput).toBe(true);
    // With a microphone the row is 330 pt: the 330 pt bar at 406 keeps Input.
    expect(at(406, true).topBarInput).toBe(true);
    expect(at(405, true).topBarInput).toBe(false);
  });
});

describe("session pill metrics: compact when the regular row does not fit", () => {
  const pill = (width: number, roundTargets = 4, inset = 0) =>
    mirrorTopBarFit({
      width,
      roundTargets,
      round: 44,
      inset,
      pillFixed: 68,
      gap: 4,
      nameMin: 64,
    });

  test("a roomy bar draws the name at regular metrics", () => {
    expect(pill(390, 4, 16)).toEqual({ nameRoom: 94, nameVisible: true, compact: false });
  });

  test("a narrow bar switches to compact metrics", () => {
    expect(pill(350, 4, 16)).toEqual({ nameRoom: 54, nameVisible: false, compact: true });
    // The scoped window row adds no second inset: the rect is already inside.
    expect(pill(350, 4, 0)).toEqual({ nameRoom: 86, nameVisible: true, compact: false });
    expect(pill(244, 4, 0).compact).toBe(true);
  });

  test("each round target takes its width and one gap back from the pill", () => {
    const roomy = pill(390, 4, 16);
    const crowded = pill(390, 5, 16);
    expect(crowded.nameRoom).toBe(roomy.nameRoom - 48);
    expect(crowded.compact).toBe(true);
  });
});

describe("Duo rail slots (Astra review: Direct Touch, Help, More; Keyboard stays)", () => {
  const window = { width: 1350, height: 900 };
  const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
  const duoChrome = (overrides: Partial<MirrorChromeInput> = {}) =>
    deriveMirrorChrome(
      base({
        platform: "ios",
        window,
        safeArea,
        hinge: verticalHinge(671, 900),
        footerSize: 44,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
        },
        ...overrides,
      }),
    );
  const layoutOf = (chrome: ReturnType<typeof deriveMirrorChrome>) => chrome.duoRailLayout!;

  test("Astra's exact geometry: 44 buttons on the band axis, safe top to safe floor", () => {
    const chrome = duoChrome();
    // Flush panel: no outer top/right/bottom margin, square corners.
    expect(chrome.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(chrome.duoRailItems).toEqual({ x: 1294, y: 32, width: 56, height: 848 });
    // The safe top is the only top limit (no pill row); the safe floor the bottom.
    expect(chrome.duoRailItems!.y).toBe(32);
    expect(900 - (chrome.duoRailItems!.y + chrome.duoRailItems!.height)).toBe(20);
    const layout = layoutOf(chrome);
    expect(layout.axisX).toBe(1322);
    expect(layout.first).toEqual({ x: 1300, y: 34, width: 44, height: 44 });
    const slots = duoRailSlots(layout, {
      inputMode: true,
      help: true,
      keyboard: true,
    });
    // 44 pt buttons in the 56 pt column: 6 pt on each side.
    expect(slots.display.x - chrome.duoRailItems!.x).toBe(6);
    expect(
      chrome.duoRailItems!.x + chrome.duoRailItems!.width - (slots.display.x + slots.display.width),
    ).toBe(6);
    expect(slots.display.width).toBe(44);
    expect(slots.display.height).toBe(44);
    // One 4 pt gap, the overlaid 1 pt divider, one 4 pt gap.
    expect(slots.display.y - layout.first.y).toBe(44 + 4 + 4);
    expect(slots.inputMode!.y - (slots.display.y + slots.display.height)).toBe(4);
    // Keyboard is pinned to the last confirmed edge, inside its 2 pt hit slop.
    expect(slots.keyboard!.y + slots.keyboard!.height).toBe(900 - 20 - 2);
  });

  test("orders Display, Direct Touch, Help, More and pins Keyboard to the bottom", () => {
    const slots = duoRailSlots(layoutOf(duoChrome()), {
      inputMode: true,
      help: true,
      keyboard: true,
    });
    // Disconnect's first hit frame at 34, then 52 to Display and 48 pt steps.
    expect(slots.display).toEqual({ x: 1300, y: 86, width: 44, height: 44 });
    expect(slots.inputMode).toEqual({ x: 1300, y: 134, width: 44, height: 44 });
    expect(slots.help).toEqual({ x: 1300, y: 182, width: 44, height: 44 });
    expect(slots.overflow).toEqual({ x: 1300, y: 230, width: 44, height: 44 });
    expect(slots.keyboard).toEqual({ x: 1300, y: 834, width: 44, height: 44 });
  });

  test("More moves up when Help folds into it", () => {
    const slots = duoRailSlots(layoutOf(duoChrome()), {
      inputMode: true,
      help: false,
      keyboard: false,
    });
    expect(slots.help).toBeNull();
    expect(slots.overflow.y).toBe(182);
    expect(slots.keyboard).toBeNull();
  });

  test("upper slots follow the rail's scroll and stay inside the scroller", () => {
    // A cramped column: the IME leaves 168 pt, Keyboard pinned at y154, so
    // the scroller ends at 150 (one gap above the footer).
    const cramped = layoutOf(duoChrome({ keyboardReservedHeight: 700 }));
    expect(cramped.viewport).toEqual({ x: 1294, y: 32, width: 56, height: 168 });
    expect(cramped.footer).toEqual({ x: 1300, y: 154, width: 44, height: 44 });
    expect(cramped.scroller).toEqual({ x: 1294, y: 32, width: 56, height: 118 });
    const options = { inputMode: true, help: true, keyboard: true };
    const unscrolled = duoRailSlots(cramped, options);
    expect(unscrolled.display.y).toBe(86);
    expect(unscrolled.inputMode!.y).toBe(104);
    // Help and More sit below the fold: clamped to the last visible slot.
    expect(unscrolled.help!.y).toBe(104);
    expect(unscrolled.overflow.y).toBe(104);
    const scrolled = duoRailSlots(cramped, options, 100);
    // Display scrolled past the top: clamped to the scroller's top.
    expect(scrolled.display.y).toBe(34);
    expect(scrolled.inputMode!.y).toBe(34);
    expect(scrolled.help!.y).toBe(82);
    expect(scrolled.overflow.y).toBe(104);
    // Keyboard is pinned and never scrolls.
    expect(scrolled.keyboard).toEqual(unscrolled.keyboard);
    expect(scrolled.keyboard!.y).toBe(154);
    // An overscroll bounce above the top counts as no scroll.
    expect(duoRailSlots(cramped, options, -30)).toEqual(unscrolled);
  });

  test("the stack height counts every drawn item", () => {
    expect(duoRailStackHeight({ inputMode: true, help: true, keyboard: true })).toBe(
      5 * 44 + 5 * 4 + 4 + 4 + 44,
    );
    expect(duoRailStackHeight({ inputMode: false, help: false, keyboard: false })).toBe(
      3 * 44 + 3 * 4,
    );
  });
});

describe("Duo right band (one width, native bar limits)", () => {
  const saved = {
    width: 951,
    height: 669,
    safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
  };
  const duoChrome = ({
    metrics,
    window = { width: saved.width, height: saved.height },
    safeArea = saved.safeArea,
    ...overrides
  }: Partial<MirrorChromeInput> = {}) =>
    deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: null,
        ...overrides,
        metrics: {
          width: window.width,
          height: window.height,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
          ...metrics,
        },
      }),
    );
  const layoutOf = (chrome: ReturnType<typeof deriveMirrorChrome>) => chrome.duoRailLayout!;

  test("951x669 with an 84 pt band: panel 867..951, axis 909, 44/48 targets centred", () => {
    const bar = { top: 46, bottom: 34, left: 0, right: 0 };
    const chrome = duoChrome({
      metrics: { ...saved, rightBarInsets: bar },
      footerSize: 44,
    });
    // One panel of the band itself, flush right; the old code started it at 811.
    expect(chrome.duoRail).toEqual({ x: 867, y: 0, width: 84, height: 669 });
    // The tallest observed capsule reserves the top; the safe floor ends the items.
    expect(chrome.duoRailItems).toEqual({ x: 867, y: 224, width: 84, height: 411 });
    const layout = layoutOf(chrome);
    // The panel midpoint stays W - R/2; the controls sit on the capsule's
    // optical center W - 48.
    expect(layout.axisX).toBe(909);
    expect(layout.centerX).toBe(903);
    expect(layout.first.x).toBe(881);
    expect(layout.first.x + layout.first.width).toBe(925);
    expect(layout.centerX - 24).toBe(879);
    expect(layout.centerX + 24).toBe(927);

    // The capsule floor is a bar limit, not a clearance added to the safe
    // top: the first hit frame starts at the largest reserve. A 0 or 60-ish
    // top cannot establish a short capsule, so the photographed tallest
    // state stays provisional.
    for (const [safeTop, capsuleBottom, obstruction] of [
      [0, 46, 0],
      [20, 46, 0],
      [46, 20, 0],
      [46, 80, 0],
      [0, 46, 80],
    ] as const) {
      const varied = duoChrome({
        metrics: {
          ...saved,
          safeArea: { ...saved.safeArea, top: safeTop },
          rightBarInsets: { ...bar, top: capsuleBottom },
          ...(obstruction > 0
            ? {
                reservedRegions: [
                  { kind: "occlusion", x: 867, y: 0, width: 84, height: obstruction },
                ],
              }
            : {}),
        },
        footerSize: 44,
      });
      expect(varied.duoRail, `safe ${safeTop} capsule ${capsuleBottom}`).toEqual(chrome.duoRail);
      expect(
        layoutOf(varied).first.y - 2,
        `safe ${safeTop} capsule ${capsuleBottom} obstruction ${obstruction}`,
      ).toBe(224);
    }

    // Scroll moves anchors, never the panel or the pinned footer.
    const slots = duoRailSlots(layout, { inputMode: true, help: true, keyboard: true }, 120);
    expect(slots.keyboard).toEqual(layout.footer);
    expect(chrome.duoRail).toEqual({ x: 867, y: 0, width: 84, height: 669 });

    // The saved small window with a confirmed free lane: 841 x 673, right 47
    // stays the 56 pt design column, panel 785..841, axis 813.
    const narrow = duoChrome({
      window: { width: 841, height: 673 },
      safeArea: { top: 0, bottom: 34, left: 0, right: 47 },
      metrics: {
        width: 841,
        height: 673,
        safeArea: { top: 0, bottom: 34, left: 0, right: 47 },
        rightBarInsets: { top: 0, bottom: 0, left: 0, right: 0 },
      },
      footerSize: 44,
    });
    expect(narrow.duoRail).toEqual({ x: 785, y: 0, width: 56, height: 673 });
    expect(layoutOf(narrow).axisX).toBe(813);

    // Zero right inset is the design column, flush.
    const plain = duoChrome({
      safeArea: { ...saved.safeArea, right: 0 },
    });
    expect(plain.duoRail).toEqual({ x: 895, y: 0, width: 56, height: 669 });

    // Safe top, IME and a stale off-owner frame move the viewport, never the panel.
    const raised = duoChrome({
      metrics: {
        ...saved,
        safeArea: { ...saved.safeArea, top: 40 },
        rightBarInsets: bar,
      },
      footerSize: 44,
    });
    const typing = duoChrome({
      metrics: { ...saved, rightBarInsets: bar },
      keyboardReservedHeight: 300,
      footerSize: 44,
    });
    const stale = duoChrome({
      metrics: {
        ...saved,
        rightBarInsets: bar,
        reservedRegions: [{ kind: "occlusion", x: 951, y: 0, width: 84, height: 669 }],
      },
      footerSize: 44,
    });
    for (const varied of [raised, typing, stale]) {
      expect(varied.duoRail).toEqual(chrome.duoRail);
    }
    expect(layoutOf(typing).footer!.y + 44 + 2).toBeLessThanOrEqual(669 - 300);
    expect(layoutOf(stale).fallback).toBe(false);
  });

  test("a full-height exclusion never leaves a tap inside the band", () => {
    const chrome = duoChrome({
      metrics: {
        ...saved,
        reservedRegions: [{ kind: "occlusion", x: 867, y: 0, width: 84, height: 669 }],
      },
      footerSize: 44,
    });
    const layout = layoutOf(chrome);
    expect(layout.fallback).toBe(true);
    // The system keeps the band; the 140 pt panel reaches the hardware edge.
    expect(chrome.duoRail!.x + chrome.duoRail!.width).toBe(951);
    expect(layout.contentReservation).toBe(140);
    for (const target of [layout.first, layout.footer!]) {
      expect(target.x + target.width + 2).toBeLessThanOrEqual(867);
      expect(target.y + target.height + 2).toBeLessThanOrEqual(669 - 34);
    }
  });
});

describe("picture floor above the IME (iPad 5, Fold H3)", () => {
  test("Galaxy cover landscape keeps a picture row and moves Hide to the bar", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "android",
        window: { width: 840, height: 360 },
        safeArea: { top: 0, bottom: 12, left: 0, right: 0 },
        keyboardReservedHeight: 248,
      }),
    );
    // The strip would end the picture at y 60; the bar owns Hide instead.
    expect(chrome.keysStrip).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.keyboardButton).not.toBeNull();
    expect(chrome.content.y).toBe(60);
    expect(chrome.content.height).toBe(52);
    expect(chrome.content.height).toBeGreaterThanOrEqual(48);
  });

  test("Duo cover keeps the horizontal strip and the picture clear with the IME up", () => {
    const input = base({
      platform: "ios",
      duo: true,
      window: { width: 678, height: 466 },
      safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
      keyboardReservedHeight: 306,
      footerSize: 44,
    });
    const chrome = deriveMirrorChrome(input);
    // The closed cover is not the open inner display: no side bar.
    expect(chrome.device).toBe("duo");
    expect(chrome.duoRail).toBeNull();
    expect(chrome.topBar).not.toBeNull();
    expect(chrome.content.height).toBeGreaterThanOrEqual(44);
    // A short pane folds the key strip into the bar instead of squeezing the
    // picture, and the bar owns the one Hide action.
    expect(chrome.keysStrip).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.keyboardButton).not.toBeNull();

    const cramped = deriveMirrorChrome({ ...input, keyboardReservedHeight: 350 });
    expect(cramped.duoRailLayout).toBeNull();
    expect(cramped.keysStrip).toBeNull();
    expect(cramped.keyboardInTopBar).toBe(true);
  });

  test("iPad short window keeps 44 pt of picture and folds the strip into the bar", () => {
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window: { width: 600, height: 500 },
        safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
        keyboardReservedHeight: 336,
      }),
    );
    expect(chrome.content.height).toBeGreaterThanOrEqual(44);
    expect(chrome.keysStrip).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.keyboardButton).not.toBeNull();
  });
});

describe("Match request slot (the virtual display ignores temporary bands)", () => {
  const matchAt = (
    input: MirrorChromeInput,
    options: { readonly floating?: boolean; readonly overlay?: boolean } = {},
  ) => deriveMatchRequestRect(deriveMirrorChrome(restingChromeInput(input)), input.window, options);

  const duo = (overrides: Partial<MirrorChromeInput> = {}): MirrorChromeInput =>
    base({
      platform: "ios",
      window: { width: 951, height: 669 },
      safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
      duo: true,
      ...overrides,
    });
  const surfaces: Array<[string, MirrorChromeInput]> = [
    [
      "iPhone",
      base({
        platform: "ios",
        iphone: true,
        window: { width: 390, height: 844 },
        safeArea: { top: 47, bottom: 34, left: 0, right: 0 },
      }),
    ],
    [
      "iPad",
      base({
        platform: "ios",
        window: { width: 820, height: 1180 },
        safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      }),
    ],
    ["Duo rail", duo({ hinge: verticalHinge(471, 669) })],
    ["Duo flat (floating toolbar)", duo()],
    ["Galaxy", base()],
    ["tabletop", base({ platform: "ios", hinge: horizontalHinge(420, 712) })],
  ];

  test("at rest the request is exactly the drawn picture slot", () => {
    for (const [, input] of surfaces) {
      expect(matchAt(input)).toEqual(deriveMirrorChrome(input).content);
    }
    // A floating toolbar overlays the picture, so the slot is the window.
    expect(matchAt(duo(), { floating: true })).toEqual({ x: 0, y: 0, width: 951, height: 669 });
  });

  test("the IME and the key row never resize the request", () => {
    for (const [name, input] of surfaces) {
      const resting = matchAt(input);
      for (const keyboardReservedHeight of [1, 248, 336, 800]) {
        expect(matchAt({ ...input, keyboardReservedHeight }), name).toEqual(resting);
      }
      expect(matchAt({ ...input, keysOpen: true }), name).toEqual(resting);
    }
    // The live slot does shrink: input stays bounded to what is drawn.
    expect(deriveMirrorChrome(base({ keyboardReservedHeight: 336 })).content.height).toBeLessThan(
      deriveMirrorChrome(base()).content.height,
    );
    expect(
      deriveMirrorChrome(duo({ hinge: verticalHinge(471, 669), keyboardReservedHeight: 336 }))
        .content.height,
    ).toBeLessThan(deriveMirrorChrome(duo({ hinge: verticalHinge(471, 669) })).content.height);
  });

  test("the Android overlay grammar draws the picture full-window at rest too", () => {
    expect(matchAt(base(), { overlay: true })).toEqual({ x: 0, y: 0, width: 712, height: 844 });
  });

  test("a slot the native composer cannot use is not carried", () => {
    expect(matchRequestSize({ x: 0, y: 0, width: 390, height: 700 })).toEqual({
      width: 390,
      height: 700,
    });
    for (const bad of [
      { x: 0, y: 0, width: 0, height: 700 },
      { x: 0, y: 0, width: 390, height: 0 },
      { x: 0, y: 0, width: -1, height: 700 },
      { x: 0, y: 0, width: Number.POSITIVE_INFINITY, height: 700 },
      { x: 0, y: 0, width: 390, height: Number.NaN },
    ]) {
      expect(matchRequestSize(bad)).toBeNull();
    }
  });
});

test("the chooser header clears the top bar and the Duo rail on every form", () => {
  const forms = [
    {
      name: "folded phone",
      input: base({
        platform: "android",
        window: { width: 390, height: 844 },
        safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      }),
      fullWindow: true,
    },
    {
      name: "unfolded phone",
      input: base({
        platform: "ios",
        duo: true,
        window: { width: 1350, height: 900 },
        safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
        hinge: verticalHinge(671, 900),
      }),
      fullWindow: true,
    },
    {
      name: "iPhone",
      input: base({
        platform: "ios",
        iphone: true,
        window: { width: 393, height: 852 },
        safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      }),
      fullWindow: false,
    },
    {
      name: "iPad",
      input: base({
        platform: "ios",
        window: { width: 1180, height: 820 },
        safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      }),
      fullWindow: false,
    },
  ];
  for (const form of forms) {
    const chrome = deriveMirrorChrome(form.input);
    // The chooser fills the picture slot, or the window when the overlay and
    // the floating Duo toolbar take it over.
    const slot: MirrorRect = form.fullWindow
      ? { x: 0, y: 0, width: form.input.window.width, height: form.input.window.height }
      : chrome.content;
    const padding = deriveChooserPadding({
      window: form.input.window,
      safeArea: form.input.safeArea,
      slot,
      topBar: chrome.topBar,
      rail: chrome.duoRail,
      bottom: 0,
    });
    // The header row's box: px-4 inside the resolved padding, one 48 pt row.
    const header: MirrorRect = {
      x: slot.x + padding.left + 16,
      y: slot.y + padding.top,
      width: Math.max(0, slot.width - padding.left - padding.right - 32),
      height: 48,
    };
    if (chrome.topBar !== null) expect(overlap(header, chrome.topBar), form.name).toBe(false);
    if (chrome.duoRail !== null) expect(overlap(header, chrome.duoRail), form.name).toBe(false);
  }
});

test("a left rail reserves only its overlap, so the window list keeps its width", () => {
  const window = { width: 951, height: 669 };
  const safeArea = { top: 0, bottom: 34, left: 0, right: 0 };
  const chrome = deriveMirrorChrome(
    base({
      platform: "ios",
      duo: true,
      window,
      safeArea,
      hinge: null,
      metrics: {
        ...window,
        safeArea,
        hasHinge: true,
        horizontalSizeClass: "regular",
        verticalBarEdge: "left",
      },
    }),
  );
  // The card pane starts at the left rail's right edge.
  expect(chrome.duoRail).not.toBeNull();
  expect(chrome.duoRail!.x).toBe(0);
  expect(chrome.content.x).toBe(chrome.duoRail!.width);

  const padding = deriveChooserPadding({
    window,
    safeArea,
    slot: chrome.content,
    topBar: chrome.topBar,
    rail: chrome.duoRail,
    bottom: 0,
  });
  // The rail is behind the slot's left edge, never its right boundary: no
  // right padding, so the list keeps its columns instead of collapsing.
  expect(padding.right).toBe(0);
  const listWidth = chrome.content.width - padding.left - padding.right - 32;
  expect(listWidth).toBe(chrome.content.width - 32);
  expect(listWidth).toBeGreaterThan(332);
});

test("the window chooser stays on one page of an active Duo fold", () => {
  const window = { width: 951, height: 669 };
  const safeArea = { top: 0, bottom: 34, left: 16, right: 16 };
  const slot: MirrorRect = {
    x: safeArea.left,
    y: 0,
    width: window.width - safeArea.left - safeArea.right,
    height: window.height - safeArea.bottom,
  };
  // The issue's book pose: the active band is x 455.5–495.5.
  const book: MirrorHinge = {
    ...verticalHinge(455.5, window.height),
    rect: { x: 455.5, y: 0, width: 40, height: window.height },
  };
  const padding = deriveChooserPadding({
    window,
    safeArea,
    slot,
    topBar: null,
    rail: null,
    bottom: 0,
    hinge: book,
  });
  // The list is confined to the left page, the tie-breaker with no rail. Every
  // card and the header row fit in the list's width, which ends before the band.
  const pageRight = book.rect.x - 8;
  const listWidth = slot.width - padding.left - padding.right - 32;
  const listRight = slot.x + padding.left + 16 + listWidth;
  expect(listRight).toBeLessThanOrEqual(pageRight);
  const band: MirrorRect = {
    x: pageRight,
    y: 0,
    width: book.rect.width + 16,
    height: window.height,
  };
  expect(overlap({ x: slot.x + padding.left + 16, y: 0, width: listWidth, height: 48 }, band)).toBe(
    false,
  );

  // Laptop pose over the picture slot the stage actually passes: the picture
  // ends above the hinge, so the chooser slot has to reach the lower page, and
  // the list must start there while that page stays free.
  const laptop: MirrorHinge = {
    ...horizontalHinge(455.5, window.width),
    rect: { x: 0, y: 455.5, width: window.width, height: 40 },
  };
  const picture: MirrorRect = {
    x: 0,
    y: 0,
    width: window.width,
    height: laptop.rect.y - 8,
  };
  const creaseBottom = laptop.rect.y + laptop.rect.height + 8;
  const chooserSlot = deriveChooserSlot({
    window,
    slot: picture,
    hinge: laptop,
    keyboardHeight: 0,
  });
  const roomy = deriveChooserPadding({
    window,
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    slot: chooserSlot,
    topBar: null,
    rail: null,
    bottom: 0,
    hinge: laptop,
    keyboardHeight: 0,
  });
  // The header row and the cards start on the lower page, not the upper one.
  expect(roomy.top).toBeGreaterThanOrEqual(creaseBottom);
  expect(chooserSlot.height).toBeGreaterThan(picture.height);
  // A keyboard that crowds the lower page gives it back to the upper one.
  expect(deriveChooserSlot({ window, slot: picture, hinge: laptop, keyboardHeight: 400 })).toEqual(
    picture,
  );

  // Open flat (an inactive band) and the closed cover keep the full width.
  const flat = deriveChooserPadding({
    window,
    safeArea,
    slot,
    topBar: null,
    rail: null,
    bottom: 0,
    hinge: { ...book, bent: false },
  });
  expect(flat).toEqual(
    deriveChooserPadding({ window, safeArea, slot, topBar: null, rail: null, bottom: 0 }),
  );
});

test("a tucked chrome reserves nothing: the picture takes the whole window", () => {
  const window = { width: 1366, height: 1024 };
  const chrome = deriveMirrorChrome(
    base({
      platform: "ios",
      iphone: false,
      window,
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      tucked: true,
    }),
  );
  expect(chrome.topBar).toBeNull();
  expect(chrome.keysStrip).toBeNull();
  expect(chrome.duoRail).toBeNull();
  expect(chrome.keyboardButton).toBeNull();
  expect(chrome.content).toEqual({ x: 0, y: 0, width: window.width, height: window.height });
});

test("the Galaxy corner band follows the Android height class", () => {
  const at = (height: number) =>
    deriveMirrorChrome(
      base({
        platform: "android",
        window: { width: 840, height },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      }),
    );
  // Compact height (< 480) has no room for the resting band; medium keeps it.
  expect(at(479).bottomBand.height).toBe(0);
  expect(at(480).bottomBand.height).toBe(56);
});
