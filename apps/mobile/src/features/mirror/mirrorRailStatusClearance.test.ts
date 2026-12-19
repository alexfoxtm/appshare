/**
 * The Duo rail never draws under the system status pill: the pill's frame and
 * the rail's top come from the same native report, and the three screens share
 * the one rail in every posture - flat, book (rail on the other edge) and the
 * folded cover's horizontal bar.
 */

import { describe, expect, test } from "vite-plus/test";

import { duoStatusPillFrame, resolveDuoRail, type DuoRailRegion } from "../../lib/duoRail.ts";
import { deriveMirrorChrome, KEY_ROW_CONTROL_GAP, mirrorKeyRowClearance } from "./mirrorChrome.ts";
import type { MirrorRect } from "./mirrorLayout.ts";

const overlap = (a: MirrorRect, b: MirrorRect): boolean =>
  a.width > 0 &&
  a.height > 0 &&
  b.width > 0 &&
  b.height > 0 &&
  a.x < b.x + b.width &&
  b.x < a.x + a.width &&
  a.y < b.y + b.height &&
  b.y < a.y + a.height;

type Insets = {
  readonly top: number;
  readonly bottom: number;
  readonly left: number;
  readonly right: number;
};

/** One posture's native report, in the owner's points. */
type Posture = {
  readonly name: string;
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: Insets;
  readonly verticalBarEdge: "none" | "left" | "right";
  readonly rightBarInsets?: Insets;
  /** The status pill as UIKit reports it: an active occlusion of the band. */
  readonly pill: DuoRailRegion;
};

const insets = (top: number, right: number, bottom: number, left = 0): Insets => ({
  top,
  right,
  bottom,
  left,
});

/**
 * The postures' reports: flat is the photographed inner display (951 x 669,
 * an 84 pt trailing band, a 204 pt pill), book the same device half-open with
 * the rail leading, folded the 466 x 678 cover. Each states its own pill.
 */
const POSTURES: ReadonlyArray<Posture> = [
  {
    name: "flat",
    window: { width: 951, height: 669 },
    safeArea: insets(0, 84, 34),
    verticalBarEdge: "right",
    // UIKit's own limit for the bar is shorter than the pill it must clear.
    rightBarInsets: insets(60, 0, 0),
    pill: { kind: "occlusion", x: 867, y: 0, width: 84, height: 204 },
  },
  {
    name: "book",
    window: { width: 678, height: 466 },
    safeArea: insets(24, 0, 20, 56),
    verticalBarEdge: "left",
    rightBarInsets: insets(60, 0, 0),
    pill: { kind: "occlusion", x: 0, y: 0, width: 56, height: 180 },
  },
  {
    name: "folded",
    window: { width: 466, height: 678 },
    safeArea: insets(24, 0, 34),
    verticalBarEdge: "none",
    pill: { kind: "occlusion", x: 266, y: 0, width: 200, height: 82 },
  },
];

function mirrorChrome(posture: Posture, keyboardReservedHeight = 0) {
  const { window, safeArea, verticalBarEdge, pill, rightBarInsets } = posture;
  return deriveMirrorChrome({
    window,
    safeArea,
    platform: "ios",
    hinge: null,
    duo: true,
    keyboardReservedHeight,
    metrics: {
      ...window,
      safeArea,
      hasHinge: true,
      horizontalSizeClass: window.width >= window.height ? "regular" : "compact",
      verticalSizeClass: window.width >= window.height ? "compact" : "regular",
      verticalBarEdge,
      reservedRegions: [pill],
      ...(rightBarInsets === undefined ? {} : { rightBarInsets }),
    },
  });
}

/** The rail the Mirror and window mode draw: the system bar's lane, or the top bar. */
function mirrorRailFrame(posture: Posture): MirrorRect {
  const chrome = mirrorChrome(posture);
  return chrome.sideBarItems ?? chrome.topBar!;
}

/** The shared rail resolution the other Duo surfaces draw through. */
function sharedRailFrame(posture: Posture): MirrorRect {
  const { window, safeArea, verticalBarEdge, pill, rightBarInsets } = posture;
  return resolveDuoRail({
    edge: verticalBarEdge === "left" ? "left" : "right",
    targetSize: 48,
    metrics: {
      ...window,
      safeArea,
      reservedRegions: [pill],
      ...(rightBarInsets === undefined ? {} : { rightBarInsets }),
    },
  }).viewport;
}

const SCREENS: ReadonlyArray<{
  readonly name: string;
  readonly frame: (posture: Posture) => MirrorRect;
}> = [
  { name: "Mirror (full screen)", frame: mirrorRailFrame },
  // Terminal draws the same native rail through the shared resolution.
  { name: "Terminal", frame: sharedRailFrame },
  // Window mode keeps the one Mirror rail while a single window is shared.
  { name: "Mirror (window mode)", frame: mirrorRailFrame },
];

function pillFrame(posture: Posture): MirrorRect {
  return duoStatusPillFrame({
    ...posture.window,
    safeArea: posture.safeArea,
    rightBarInsets: posture.rightBarInsets,
    reservedRegions: [posture.pill],
    edge: posture.verticalBarEdge === "left" ? "left" : "right",
  });
}

describe("the Duo rail clears the status pill", () => {
  const CASES = POSTURES.flatMap((posture) =>
    SCREENS.map((screen) => ({ label: `${screen.name} in ${posture.name}`, posture, screen })),
  );
  test.each(CASES)("$label", ({ posture, screen }) => {
    const pill = pillFrame(posture);
    // The pill is the reported frame, never a guessed constant.
    expect(pill.y + pill.height).toBeGreaterThanOrEqual(posture.pill.y + posture.pill.height);
    const rail = screen.frame(posture);
    expect(overlap(rail, pill), `rail ${JSON.stringify(rail)} pill ${JSON.stringify(pill)}`).toBe(
      false,
    );
  });

  test("the rail's top is the pill's own lower edge when the pill is in its band", () => {
    for (const posture of POSTURES.filter((entry) => entry.verticalBarEdge !== "none")) {
      const pill = pillFrame(posture);
      const rail = mirrorChrome(posture).sideBarItems!;
      expect(rail.y).toBe(pill.y + pill.height);
    }
  });

  test("the key row ends at a trailing rail in flat posture", () => {
    const posture = POSTURES.find((entry) => entry.name === "flat")!;
    const chrome = mirrorChrome(posture, 200);
    expect(chrome.keysStrip).not.toBeNull();
    // The row stops where the rail's column starts: nothing of it runs under
    // the rail, so the old trailing pad is gone.
    expect(chrome.keysStrip!.x + chrome.keysStrip!.width).toBe(chrome.sideBar!.x);
    const clearance = mirrorKeyRowClearance({ strip: chrome.keysStrip, rail: chrome.sideBar });
    // The row ends at the rail's column: reserve the one visible gap.
    expect(clearance).toEqual({ left: 0, right: KEY_ROW_CONTROL_GAP });
    expect(chrome.keysStrip!.x + chrome.keysStrip!.width - clearance.right).toBeLessThanOrEqual(
      chrome.sideBar!.x - KEY_ROW_CONTROL_GAP,
    );
  });

  test("the key row starts at a leading rail in book posture", () => {
    // The reviewed book report: 678 x 466, a 180 pt pill, a 200 pt keyboard.
    const posture = POSTURES.find((entry) => entry.name === "book")!;
    const chrome = mirrorChrome(posture, 200);
    expect(chrome.keysStrip).toEqual({ x: 56, y: 222, width: 622, height: 44 });
    expect(chrome.sideBarItems).toEqual({ x: 0, y: 180, width: 56, height: 266 });
    // The rail is on the leading edge: the row begins at its right edge, so
    // the first key is never under it and no leading pad is needed either.
    expect(chrome.keysStrip!.x).toBe(chrome.sideBar!.x + chrome.sideBar!.width);
    const clearance = mirrorKeyRowClearance({ strip: chrome.keysStrip, rail: chrome.sideBar });
    // The row starts at the rail's right edge: reserve the one visible gap.
    expect(clearance).toEqual({ left: KEY_ROW_CONTROL_GAP, right: 0 });
    expect(chrome.keysStrip!.x + clearance.left).toBeGreaterThanOrEqual(
      chrome.sideBar!.x + chrome.sideBar!.width + KEY_ROW_CONTROL_GAP,
    );
  });
});
