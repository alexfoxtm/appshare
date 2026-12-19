/**
 * Chrome geometry matrix from the Neon rail spec: the horizontal grammar (top
 * bar + bottom corner band) on Galaxy, iPad and iPhone, the system's side bar
 * wherever UIKit stands its bars on an edge, the banner and IME bands reserved
 * before the picture, and the picture slot never overlapping a control.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveChooserPadding,
  deriveChooserSlot,
  deriveMatchRequestRect,
  deriveMirrorChrome,
  foldBarAuditLine,
  KEY_ROW_CONTROL_GAP,
  matchRequestSize,
  mirrorBarPlacement,
  mirrorChromeDevice,
  mirrorKeyRowClearance,
  mirrorTopBarFit,
  mirrorTopBarRow,
  restingChromeInput,
  windowIsSmallerThanScreen,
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

describe("session controls follow the system's vertical bar", () => {
  test("a reported left or right edge chooses the side bar, none keeps the strip", () => {
    expect(mirrorBarPlacement({ verticalBarEdge: "left" })).toBe("verticalBar");
    expect(mirrorBarPlacement({ verticalBarEdge: "right" })).toBe("verticalBar");
    expect(mirrorBarPlacement({ verticalBarEdge: "none" })).toBe("topStrip");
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
      expect(chrome.sideBar).toBeNull();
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
    expect(chrome.sideBar).toBeNull();
    // The strip clears the safe top and the picture starts under it. The
    // strip itself keeps the fold's page, so it never spans the band.
    expect(chrome.topBar).toEqual({ x: 0, y: 36, width: 438, height: 52 });
    expect(chrome.content.y).toBe(92);
    // The fold is in the way: the picture keeps one page, clear of the band
    // (the wider side; a tie keeps the leading page).
    expect(chrome.content.x).toBe(0);
    expect(chrome.content.width).toBe(438);
  });

  test("Duo folded portrait: the top bar shares the band with the status block", () => {
    const window = { width: 466, height: 678 };
    // The status bar hidden by the Mirror leaves a short safe top; the block
    // still reaches below it and is the band that matters.
    const safeArea = { top: 24, bottom: 34, left: 0, right: 0 };
    const status = { kind: "occlusion" as const, x: 266, y: 0, width: 200, height: 82 };
    const camera = { kind: "occlusion" as const, x: 399.67, y: 29.33, width: 37, height: 37 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "none",
          reservedRegions: [camera, status],
        },
      }),
    );
    expect(chrome.device).toBe("duo");
    expect(chrome.topBar).not.toBeNull();
    // The bar keeps the free end of the band: no control sits under the
    // status block, and the page below clears the whole band.
    expect(overlap(chrome.topBar!, status)).toBe(false);
    expect(chrome.topBar!.x + chrome.topBar!.width).toBeLessThanOrEqual(status.x);
    expect(chrome.topBar!.y).toBe(0);
    expect(chrome.content.y).toBeGreaterThanOrEqual(status.height);
  });

  test("Duo folded portrait: a leading status block pushes the bar right", () => {
    const window = { width: 466, height: 678 };
    const safeArea = { top: 82, bottom: 34, left: 0, right: 0 };
    const status = { kind: "occlusion" as const, x: 0, y: 0, width: 200, height: 82 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "none",
          reservedRegions: [status],
        },
      }),
    );
    expect(chrome.topBar).not.toBeNull();
    expect(overlap(chrome.topBar!, status)).toBe(false);
    expect(chrome.topBar!.x).toBeGreaterThanOrEqual(status.x + status.width);
  });

  test("Duo portrait keeps the Keyboard toggle in the bar, never beside the key strip", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    for (const keys of [{ keyboardReservedHeight: 300 }, { keysOpen: true }]) {
      const chrome = deriveMirrorChrome(
        base({
          platform: "ios",
          duo: true,
          window,
          safeArea,
          hinge: verticalHinge(446, 1350),
          ...keys,
        }),
      );
      expect(chrome.device).toBe("duo");
      expect(chrome.keysStrip).not.toBeNull();
      // The bar owns the one toggle, and its slot sits inside the bar.
      expect(chrome.keyboardInTopBar).toBe(true);
      expect(chrome.keyboardButton).not.toBeNull();
      expect(overlap(chrome.keyboardButton!, chrome.topBar!)).toBe(true);
      // Nothing round floats at the strip's end.
      expect(overlap(chrome.keyboardButton!, chrome.keysStrip!)).toBe(false);
    }
  });

  test("Duo clamshell lowers the bar without handing the keyboard toggle to the strip", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    for (const keys of [{ keyboardReservedHeight: 300 }, { keysOpen: true }]) {
      const chrome = deriveMirrorChrome(
        base({
          platform: "ios",
          duo: true,
          window,
          safeArea,
          hinge: horizontalHinge(700, 900),
          metrics: {
            ...window,
            safeArea,
            hasHinge: true,
            horizontalSizeClass: "compact",
            verticalBarEdge: "none",
            reservedRegions: [],
          },
          ...keys,
        }),
      );
      expect(chrome.device).toBe("duo");
      expect(chrome.keysStrip).not.toBeNull();
      expect(chrome.keyboardInTopBar).toBe(true);
      expect(chrome.keyboardButton).not.toBeNull();
      // The bar's lower-page slot keeps the toggle; the strip stays keys-only.
      expect(overlap(chrome.keyboardButton!, chrome.topBar!)).toBe(true);
      expect(overlap(chrome.keyboardButton!, chrome.keysStrip!)).toBe(false);
    }
  });

  test("Duo landscape: the system bar floats, the picture runs under it to the edge", () => {
    const window = { width: 1350, height: 900 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 56 };
    const at = (bent: boolean | null) =>
      deriveMirrorChrome(
        base({
          platform: "ios",
          window,
          safeArea,
          hinge: { ...verticalHinge(671, 900), bent },
          metrics: {
            ...window,
            safeArea,
            hasHinge: true,
            horizontalSizeClass: "regular",
            verticalBarEdge: "right",
          },
        }),
      );
    // A flat report is one picture across the crease, up to the bar.
    const flat = at(false);
    expect(flat.sideBar).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(flat.sideBarItems).toEqual({ x: 1294, y: 32, width: 56, height: 848 });
    expect(flat.content).toEqual({ x: 0, y: 32, width: 1350, height: 848 });
    // iOS reports the active band with no angle: it still divides, and the
    // picture keeps the wider page on the far side of the bar.
    for (const bent of [true, null]) {
      const chrome = at(bent);
      expect(chrome.content, `bent ${bent}`).toEqual({ x: 687, y: 32, width: 663, height: 848 });
      // The bar floats over the picture; the crease is what the picture avoids.
      expect(chrome.content.x, `bent ${bent}`).toBeGreaterThanOrEqual(671 + 8);
    }
  });

  test("Duo landscape: the stream centres between the insets, deeper one on both ends", () => {
    const window = { width: 951, height: 669 };
    // The real Duo's inner display in landscape: no status area above, the home
    // indicator below, and the system bar's column on the right.
    const safeArea = { top: 0, bottom: 34, left: 0, right: 84 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        window,
        safeArea,
        duo: true,
        hinge: null,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "right",
        },
      }),
    );
    // One inset on both ends, so the slot's centre is the window's: a Fit picture
    // inside it has the same black band above and below, never a top offset.
    expect(chrome.content.y).toBe(34);
    expect(chrome.content.y + chrome.content.height).toBe(669 - 34);
    expect(chrome.content.y + chrome.content.height / 2).toBe(669 / 2);
    // The bar's lane starts under the status capsule even before UIKit reports
    // it: on the inner display the 84 pt band carries the photographed floor.
    expect(chrome.sideBarItems?.y).toBe(224);
  });

  test("Duo upright with a vertical crease: the strip until the system reports its bar", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 56 };
    const at = (verticalBarEdge: "none" | "right") =>
      deriveMirrorChrome(
        base({
          platform: "ios",
          duo: true,
          window,
          safeArea,
          hinge: verticalHinge(446, 1350),
          metrics: {
            ...window,
            safeArea,
            hasHinge: true,
            horizontalSizeClass: "regular",
            verticalBarEdge,
          },
        }),
      );
    const strip = at("none");
    expect(strip.vertical).toBe(false);
    expect(strip.topBar).not.toBeNull();
    expect(strip.sideBar).toBeNull();
    // Without the bar the picture still keeps one page of the fold.
    expect(strip.content.x).toBe(0);
    expect(strip.content.width).toBe(438);
    // With the bar reported, the picture keeps to the wider pane, clear of the fold.
    const bar = at("right");
    expect(bar.vertical).toBe(true);
    expect(bar.sideBar).toEqual({ x: 844, y: 0, width: 56, height: 1350 });
    expect(bar.content).toEqual({ x: 462, y: 32, width: 438, height: 1298 });
  });

  test("Duo landscape, horizontal crease at 420: split picture stops above it, merged spans", () => {
    const window = { width: 900, height: 840 };
    const safeArea = { top: 24, bottom: 20, left: 0, right: 56 };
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
    expect(split.content).toEqual({ x: 0, y: 24, width: 900, height: 388 });
    expect(split.content.y + split.content.height).toBe(420 - 8);
    // Split off (no hinge passed): one picture spans the fold to the safe floor.
    const merged = deriveMirrorChrome(
      base({ platform: "ios", duo: true, window, safeArea, hinge: null, metrics }),
    );
    expect(merged.content).toEqual({ x: 0, y: 24, width: 900, height: 796 });
    expect(merged.content.y + merged.content.height).toBe(840 - 20);
  });

  test("Duo clamshell: the bar takes the lower page, the picture the upper one", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const hinge = horizontalHinge(700, 900);
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge,
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "none",
          reservedRegions: [],
        },
      }),
    );
    expect(chrome.device).toBe("duo");
    expect(chrome.vertical).toBe(false);
    // The picture owns the upper page, from the safe top to the crease.
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 900, height: 700 - 8 - 32 });
    // The controls own the lower page, wholly under the crease.
    expect(chrome.topBar).toEqual({ x: 0, y: 700 + 8 + 8 + 4, width: 900, height: 52 });
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
    const creaseBand = { x: 0, y: 692, width: 900, height: 16 };
    expect(overlap(chrome.topBar!, creaseBand)).toBe(false);
  });

  test("Duo clamshell: a lower-page bar ignores the top status band", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const status = { kind: "occlusion" as const, x: 700, y: 0, width: 200, height: 82 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: horizontalHinge(700, 900),
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "none",
          reservedRegions: [status],
        },
      }),
    );
    // A bar below the crease is not in the status band: plain height and full width.
    expect(chrome.topBar).toEqual({ x: 0, y: 700 + 8 + 8 + 4, width: 900, height: 52 });
    expect(overlap(chrome.topBar!, status)).toBe(false);
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 900, height: 700 - 8 - 32 });
  });

  test("Duo clamshell: the bar goes below the crease only when the lower page holds it", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const status = { kind: "occlusion" as const, x: 700, y: 0, width: 200, height: 82 };
    const at = (y: number) =>
      deriveMirrorChrome(
        base({
          platform: "ios",
          duo: true,
          window,
          safeArea,
          hinge: horizontalHinge(y, 900),
        }),
      );
    // Exact fit: the lower page from the crease to the safe bottom is the bar plus a gap.
    const exact = at(1258);
    expect(exact.topBar).toEqual({ x: 0, y: 1278, width: 900, height: 52 });
    expect(exact.content).toEqual({ x: 0, y: 32, width: 900, height: 1258 - 8 - 32 });
    // One point less and the bar stays on top of the picture.
    const short = at(1259);
    expect(short.topBar).toEqual({ x: 0, y: 36, width: 900, height: 52 });
    expect(short.content.y).toBe(92);
    // With the bar on top, the top status band still applies.
    const shared = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: horizontalHinge(1259, 900),
        metrics: {
          ...window,
          safeArea,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "none",
          reservedRegions: [status],
        },
      }),
    );
    expect(shared.topBar).toEqual({ x: 0, y: 0, width: 700, height: 82 });
    // A horizontal crease with no reported angle is still a clamshell.
    const noAngle = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: { ...horizontalHinge(700, 900), bent: null },
      }),
    );
    expect(noAngle.topBar?.y).toBe(700 + 8 + 8 + 4);
    expect(noAngle.content.y).toBe(32);
  });

  test("Duo clamshell: the key strip is measured against the picture top", () => {
    const window = { width: 900, height: 1350 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
    const chrome = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea,
        hinge: horizontalHinge(700, 900),
        keyboardReservedHeight: 520,
      }),
    );
    // The strip clears the lower-page bar, and the picture above the crease is
    // not squeezed by the bar's floor: the floor starts at the safe top.
    expect(chrome.keysStrip).toEqual({ x: 0, y: 830 - 44, width: 900, height: 44 });
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.content).toEqual({ x: 0, y: 32, width: 900, height: 700 - 8 - 32 });
  });

  test("Duo key strip ends where the rail begins; the rail never covers its keys", () => {
    const window = { width: 1350, height: 900 };
    const safeArea = { top: 32, bottom: 20, left: 0, right: 56 };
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
    // The row stops at the rail's column instead of running under its end: the
    // rail's buttons never sit on a key.
    expect(chrome.keysStrip).toEqual({ x: 0, y: 500 - 44, width: 1294, height: 44 });
    expect(overlap(chrome.keysStrip!, chrome.sideBar!)).toBe(false);
    expect(chrome.keysStrip!.x + chrome.keysStrip!.width).toBeLessThanOrEqual(chrome.sideBar!.x);
    // The column runs behind the IME; its items stop at the safe floor.
    expect(chrome.sideBar).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
    expect(chrome.sideBarItems).toEqual({ x: 1294, y: 32, width: 56, height: 848 });

    // Book posture: the rail stands on the leading edge, so the row starts
    // after it and keeps every key to its right reachable.
    const book = deriveMirrorChrome(
      base({
        platform: "ios",
        duo: true,
        window,
        safeArea: { ...safeArea, left: 56, right: 0 },
        hinge: null,
        keyboardReservedHeight: 400,
        metrics: {
          ...window,
          safeArea: { ...safeArea, left: 56, right: 0 },
          hasHinge: true,
          horizontalSizeClass: "regular",
          verticalBarEdge: "left",
        },
      }),
    );
    expect(book.keysStrip).toEqual({ x: 56, y: 500 - 44, width: 1294, height: 44 });
    expect(overlap(book.keysStrip!, book.sideBar!)).toBe(false);
    expect(book.keysStrip!.x).toBeGreaterThanOrEqual(book.sideBar!.x + book.sideBar!.width);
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
    expect(chrome.sideBar).toBeNull();
    expect(chrome.sideBarItems).toBeNull();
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

  test("Flex: the stream takes the top page, the action row its bottom edge", () => {
    const hinge = horizontalHinge(420, 712);
    const chrome = deriveMirrorChrome(base({ hinge }));
    expect(chrome.content).toEqual({ x: 0, y: 24, width: 712, height: 388 });
    // One row on the controls page's bottom edge: Keyboard is in it, not in a corner.
    expect(chrome.topBar).toEqual({ x: 0, y: 772, width: 712, height: 56 });
    expect(chrome.keyboardButton).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(true);
    // The touchpad fills what the crease and the row leave.
    expect(chrome.fold).toEqual({
      posture: "flex",
      picturePage: chrome.content,
      controlsPage: { x: 0, y: 436, width: 712, height: 392 },
      glass: { x: 0, y: 0, width: 712, height: 412 },
      actionRow: { x: 0, y: 772, width: 712, height: 56 },
      touchpad: { x: 0, y: 436, width: 712, height: 332 },
    });
    for (const rect of drawn(chrome)) expect(overlap(rect, crease(hinge))).toBe(false);
    expect(overlap(chrome.content, chrome.topBar!)).toBe(false);
  });

  test("Flex: the key row sits between the touchpad and the action row", () => {
    const chrome = deriveMirrorChrome(base({ hinge: horizontalHinge(420, 712), keysOpen: true }));
    expect(chrome.keysStrip).toEqual({ x: 0, y: 720, width: 712, height: 48 });
    expect(chrome.fold?.posture).toBe("flex");
    if (chrome.fold?.posture !== "flex") throw new Error("expected a Flex plan");
    expect(chrome.fold.touchpad).toEqual({ x: 0, y: 436, width: 712, height: 280 });
  });

  test("Flex with the IME under the row keeps the dock; one over it falls back", () => {
    const hinge = horizontalHinge(420, 712);
    const docked = deriveMirrorChrome(base({ hinge, keyboardReservedHeight: 300 }));
    expect(docked.fold?.posture).toBe("flex");
    // The row rides the IME's top; the touchpad keeps the least real height.
    expect(docked.topBar).toEqual({ x: 0, y: 488, width: 712, height: 56 });
    // No room for the key row between the crease and the row: the bar owns Keyboard.
    expect(docked.keysStrip).toBeNull();
    expect(docked.keyboardInTopBar).toBe(true);
    expect(docked.content).toEqual({ x: 0, y: 24, width: 712, height: 388 });

    // The IME reaches the crease: the flat grammar keeps the bar in view above it.
    const covered = deriveMirrorChrome(base({ hinge, keyboardReservedHeight: 400 }));
    expect(covered.fold).toBeNull();
    expect(covered.topBar).toEqual({ x: 0, y: 24, width: 712, height: 56 });
    expect(covered.content).toEqual({ x: 0, y: 84, width: 712, height: 328 });
  });

  test("Flex: a page too short for a touchpad and the row falls back to the flat grammar", () => {
    // Crease bottom 736 leaves 32 pt above the row: under the least touchpad.
    const chrome = deriveMirrorChrome(base({ hinge: horizontalHinge(720, 712) }));
    expect(chrome.fold).toBeNull();
    expect(chrome.topBar).toEqual({ x: 0, y: 24, width: 712, height: 56 });
  });

  test("book: the controls take one page, the stream the other", () => {
    const hinge = verticalHinge(356, 844);
    const chrome = deriveMirrorChrome(base({ hinge }));
    expect(chrome.vertical).toBe(false);
    expect(chrome.sideBar).toBeNull();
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

  test("book: a crease left of centre puts the controls on the right page", () => {
    const hinge = verticalHinge(200, 844);
    const chrome = deriveMirrorChrome(base({ hinge }));
    // Hinge centre 204 is left of the window's 356: the wider right page
    // holds the controls and the stream keeps the left one.
    expect(chrome.topBar).toEqual({ x: 216, y: 24, width: 496, height: 56 });
    expect(chrome.keyboardButton).toEqual({ x: 652, y: 776, width: 48, height: 48 });
    expect(chrome.topBarHelp).toBe(true);
    expect(chrome.content).toEqual({ x: 0, y: 24, width: 192, height: 804 });
    expect(chrome.fold).toEqual({
      posture: "book",
      picturePage: chrome.content,
      controlsPage: { x: 216, y: 24, width: 496, height: 804 },
      glass: { x: 0, y: 0, width: 192, height: 844 },
    });
    for (const rect of drawn(chrome)) expect(overlap(rect, crease(hinge))).toBe(false);
  });

  test("the fold audit names the crease and the bar, and proves they miss", () => {
    const hinge = verticalHinge(356, 844);
    const chrome = deriveMirrorChrome(base({ hinge }));
    expect(foldBarAuditLine(hinge, chrome.topBar!)).toBe(
      "[mirror] fold=vertical hinge={x:356 y:0 w:8 h:844} bar={x:0 y:24 w:348 h:56} intersect=false",
    );
    // The verdict is measured, not written: a bar moved onto the band reports it.
    expect(foldBarAuditLine(hinge, { x: 350, y: 24, width: 48, height: 56 })).toContain(
      "intersect=true",
    );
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
      expect(chrome.sideBar).toBeNull();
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
    expect(portrait.sideBar).toBeNull();
    expect(portrait.sideBarItems).toBeNull();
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
    });
    const chrome = deriveMirrorChrome(input);
    // The closed cover is not the open inner display: no side bar.
    expect(chrome.device).toBe("duo");
    expect(chrome.sideBar).toBeNull();
    expect(chrome.topBar).not.toBeNull();
    expect(chrome.content.height).toBeGreaterThanOrEqual(44);
    // A short pane folds the key strip into the bar instead of squeezing the
    // picture, and the bar owns the one Hide action.
    expect(chrome.keysStrip).toBeNull();
    expect(chrome.keyboardInTopBar).toBe(true);
    expect(chrome.keyboardButton).not.toBeNull();

    const cramped = deriveMirrorChrome({ ...input, keyboardReservedHeight: 350 });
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
      rail: chrome.sideBar,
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
    if (chrome.sideBar !== null) expect(overlap(header, chrome.sideBar), form.name).toBe(false);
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
  expect(chrome.sideBar).not.toBeNull();
  expect(chrome.sideBar!.x).toBe(0);
  expect(chrome.content.x).toBe(chrome.sideBar!.width);

  const padding = deriveChooserPadding({
    window,
    safeArea,
    slot: chrome.content,
    topBar: chrome.topBar,
    rail: chrome.sideBar,
    bottom: 0,
  });
  // The rail is behind the slot's left edge, never its right boundary: no
  // right padding, so the list keeps its columns instead of collapsing.
  expect(padding.right).toBe(0);
  const listWidth = chrome.content.width - padding.left - padding.right - 32;
  expect(listWidth).toBe(chrome.content.width - 32);
  expect(listWidth).toBeGreaterThan(332);
});

test("the chooser scrolls its list above the local keyboard", () => {
  const window = { width: 390, height: 844 };
  const safeArea = { top: 0, bottom: 0, left: 0, right: 0 };
  // A slot that reaches behind the IME (the overlay grammar's full window):
  // the list keeps a bottom inset equal to the covered part, so the last
  // section can scroll above the keyboard instead of hiding under it.
  const behind: MirrorRect = { x: 0, y: 0, width: window.width, height: window.height };
  expect(
    deriveChooserPadding({
      window,
      safeArea,
      slot: behind,
      topBar: null,
      rail: null,
      bottom: 12,
      keyboardHeight: 336,
    }).bottom,
  ).toBe(336);
  // A slot already above the IME takes no extra inset.
  const above: MirrorRect = { x: 0, y: 0, width: window.width, height: window.height - 336 };
  expect(
    deriveChooserPadding({
      window,
      safeArea,
      slot: above,
      topBar: null,
      rail: null,
      bottom: 12,
      keyboardHeight: 336,
    }).bottom,
  ).toBe(12);
});

test.each([
  {
    name: "no keyboard keeps only the list's own bottom",
    keyboardHeight: undefined,
    slotHeight: 844,
    bottom: 12,
    expected: 12,
  },
  {
    name: "a zero keyboard keeps only the list's own bottom",
    keyboardHeight: 0,
    slotHeight: 844,
    bottom: 12,
    expected: 12,
  },
  {
    name: "a slot ending inside the keyboard insets by the covered part",
    keyboardHeight: 336,
    slotHeight: 700,
    bottom: 12,
    expected: 192,
  },
  {
    name: "a keyboard taller than the window clamps its top at zero",
    keyboardHeight: 900,
    slotHeight: 844,
    bottom: 12,
    expected: 844,
  },
  {
    name: "the list's own bottom wins when larger than the keyboard overlap",
    keyboardHeight: 200,
    slotHeight: 844,
    bottom: 400,
    expected: 400,
  },
] as const)(
  "chooser keyboard padding: $name",
  ({ keyboardHeight, slotHeight, bottom, expected }) => {
    const window = { width: 390, height: 844 };
    const slot: MirrorRect = { x: 0, y: 0, width: window.width, height: slotHeight };
    const padding = deriveChooserPadding({
      window,
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      slot,
      topBar: null,
      rail: null,
      bottom,
      ...(keyboardHeight === undefined ? {} : { keyboardHeight }),
    });
    expect(padding.bottom).toBe(expected);
  },
);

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

  // An active band divides whether or not iOS reports an angle; only a flat
  // report (or the closed cover, with no band) keeps the full width.
  for (const bent of [true, null]) {
    const confined = deriveChooserPadding({
      window,
      safeArea,
      slot,
      topBar: null,
      rail: null,
      bottom: 0,
      hinge: { ...book, bent },
    });
    expect(confined, `bent ${bent}`).toEqual(padding);
  }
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
  expect(chrome.sideBar).toBeNull();
  expect(chrome.keyboardButton).toBeNull();
  expect(chrome.content).toEqual({ x: 0, y: 0, width: window.width, height: window.height });
});

test.each([
  {
    name: "iPad landscape with an IME, key row, window chrome and microphone",
    device: "ipad",
    input: base({
      platform: "ios",
      iphone: false,
      window: { width: 1366, height: 1024 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      keyboardReservedHeight: 300,
      keysOpen: true,
      windowed: true,
      microphone: true,
      tucked: true,
    }),
  },
  {
    name: "iPhone portrait with the software keyboard",
    device: "iphone",
    input: base({
      platform: "ios",
      iphone: true,
      window: { width: 390, height: 844 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      keyboardReservedHeight: 336,
      tucked: true,
    }),
  },
  {
    name: "Duo with a left system bar",
    device: "duo",
    input: base({
      platform: "ios",
      duo: true,
      window: { width: 951, height: 669 },
      safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
      metrics: {
        width: 951,
        height: 669,
        safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
        hasHinge: true,
        horizontalSizeClass: "regular",
        verticalBarEdge: "left",
        reservedRegions: [],
      },
      tucked: true,
    }),
  },
  {
    name: "Galaxy Flex fold",
    device: "galaxy",
    input: base({ hinge: horizontalHinge(420, 712), tucked: true }),
  },
  {
    name: "Galaxy book fold",
    device: "galaxy",
    input: base({ hinge: verticalHinge(356, 844), tucked: true }),
  },
  {
    name: "negative window bounds",
    device: "galaxy",
    input: base({ window: { width: -100, height: -50 }, tucked: true }),
  },
  {
    name: "zero window bounds",
    device: "galaxy",
    input: base({ window: { width: 0, height: 0 }, tucked: true }),
  },
] as const)("a tucked $name chrome drops every band, rail and fold", ({ device, input }) => {
  const width = Math.max(0, input.window.width);
  const height = Math.max(0, input.window.height);
  expect(deriveMirrorChrome(input)).toEqual({
    device,
    vertical: false,
    topBar: null,
    bottomBand: { x: 0, y: height, width: 0, height: 0 },
    keyboardButton: null,
    keyboardInTopBar: false,
    topBarHelp: false,
    topBarInput: false,
    clipboardButton: null,
    keysStrip: null,
    sideBar: null,
    sideBarItems: null,
    content: { x: 0, y: 0, width, height },
    topBarScoped: false,
    fold: null,
  });
});

test("tucked: false leaves every grammar identical to an absent flag", () => {
  const inputs = [
    base({
      platform: "ios",
      window: { width: 1366, height: 1024 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
    }),
    base({
      platform: "ios",
      duo: true,
      window: { width: 951, height: 669 },
      safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
      metrics: {
        width: 951,
        height: 669,
        safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
        hasHinge: true,
        horizontalSizeClass: "regular",
        verticalBarEdge: "left",
        reservedRegions: [],
      },
    }),
    base({ hinge: verticalHinge(356, 844) }),
  ];
  for (const input of inputs) {
    expect(deriveMirrorChrome({ ...input, tucked: false })).toEqual(deriveMirrorChrome(input));
  }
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

test("an iPad window is windowed only when it is smaller than its screen", () => {
  const screen = { width: 802, height: 802 };
  // Full screen, both orientations: the window is the screen.
  expect(windowIsSmallerThanScreen(screen, screen)).toBe(false);
  expect(windowIsSmallerThanScreen({ width: 802, height: 802 }, screen)).toBe(false);
  // Split View halves and Stage Manager windows are smaller in one axis.
  expect(windowIsSmallerThanScreen({ width: 401, height: 802 }, screen)).toBe(true);
  expect(windowIsSmallerThanScreen({ width: 802, height: 401 }, screen)).toBe(true);
  expect(windowIsSmallerThanScreen({ width: 600, height: 800 }, screen)).toBe(true);
  expect(windowIsSmallerThanScreen({ width: 840, height: 700 }, screen)).toBe(true);
  // A 1 pt rounding difference is still full screen.
  expect(windowIsSmallerThanScreen({ width: 801, height: 802 }, screen)).toBe(false);
});

describe("Galaxy split-screen and freeform windows", () => {
  const inside = (rect: MirrorRect, window: { width: number; height: number }): boolean =>
    rect.x >= 0 &&
    rect.y >= 0 &&
    rect.width >= 0 &&
    rect.height >= 0 &&
    rect.x + rect.width <= window.width &&
    rect.y + rect.height <= window.height;

  test.each([
    {
      name: "split top half",
      window: { width: 802, height: 401 },
      safeArea: { top: 24, bottom: 0, left: 0, right: 0 },
    },
    {
      name: "split bottom half",
      window: { width: 802, height: 401 },
      safeArea: { top: 0, bottom: 24, left: 0, right: 0 },
    },
    {
      name: "split left half",
      window: { width: 401, height: 802 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
    },
    {
      name: "split right half with the nav bar on the left",
      window: { width: 401, height: 802 },
      safeArea: { top: 24, bottom: 16, left: 24, right: 0 },
    },
    {
      name: "freeform drag-size",
      window: { width: 600, height: 800 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
    },
  ])("$name keeps every control inside the window", ({ window, safeArea }) => {
    for (const keyboardReservedHeight of [0, 300]) {
      const chrome = deriveMirrorChrome(base({ window, safeArea, keyboardReservedHeight }));
      const rects = [
        chrome.topBar,
        chrome.bottomBand,
        chrome.keyboardButton,
        chrome.keysStrip,
        chrome.content,
      ].filter((rect): rect is MirrorRect => rect !== null);
      for (const rect of rects) expect(inside(rect, window)).toBe(true);
    }
  });
});

describe("the key row's clearance past a floating control", () => {
  const strip: MirrorRect = { x: 0, y: 500, width: 951, height: 44 };

  test("a trailing rail keeps its overlap plus the visible gap", () => {
    const rail: MirrorRect = { x: 867, y: 0, width: 84, height: 669 };
    expect(mirrorKeyRowClearance({ strip, rail })).toEqual({
      left: 0,
      right: 951 - 867 + KEY_ROW_CONTROL_GAP,
    });
  });

  test("a leading rail in book posture keeps the first key clear", () => {
    const rail: MirrorRect = { x: 0, y: 180, width: 56, height: 266 };
    expect(mirrorKeyRowClearance({ strip, rail })).toEqual({
      left: 56 + KEY_ROW_CONTROL_GAP,
      right: 0,
    });
  });

  test("a rail fully outside the row reserves nothing", () => {
    const rail: MirrorRect = { x: 1000, y: 0, width: 84, height: 669 };
    expect(mirrorKeyRowClearance({ strip, rail })).toEqual({ left: 0, right: 0 });
  });

  test("a rail ending flush with the row still keeps the visible gap", () => {
    // The Duo's bar: the strip stops exactly where the rail's column starts.
    expect(
      mirrorKeyRowClearance({ strip, rail: { x: 951, y: 0, width: 84, height: 669 } }),
    ).toEqual({ left: 0, right: KEY_ROW_CONTROL_GAP });
    // Book: the strip begins exactly at the rail's right edge.
    expect(
      mirrorKeyRowClearance({
        strip: { ...strip, x: 56, width: 622 },
        rail: { x: 0, y: 180, width: 56, height: 266 },
      }),
    ).toEqual({ left: KEY_ROW_CONTROL_GAP, right: 0 });
  });

  test("the gap is a parameter and never negative", () => {
    const rail: MirrorRect = { x: 867, y: 0, width: 84, height: 669 };
    expect(mirrorKeyRowClearance({ strip, rail, gap: 0 })).toEqual({ left: 0, right: 84 });
    expect(mirrorKeyRowClearance({ strip, rail, gap: -20 })).toEqual({ left: 0, right: 84 });
  });

  test("a missing strip or rail, or an empty one, needs no inset", () => {
    const rail: MirrorRect = { x: 867, y: 0, width: 84, height: 669 };
    expect(mirrorKeyRowClearance({ strip: null, rail })).toEqual({ left: 0, right: 0 });
    expect(mirrorKeyRowClearance({ strip, rail: null })).toEqual({ left: 0, right: 0 });
    expect(mirrorKeyRowClearance({ strip, rail: { ...rail, width: 0 } })).toEqual({
      left: 0,
      right: 0,
    });
  });
});
