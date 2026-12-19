/**
 * The Duo rail's two frames: the tucked reveal handle and the status pill it
 * must never cover. The pill comes from the one native report (or its
 * photographed floor), and the handle from the rail's own edge below it.
 */

import { describe, expect, test } from "vite-plus/test";

import { duoStatusPillFrame, type DuoRailRegion } from "../../lib/duoRail.ts";
import {
  deriveMirrorChrome,
  deriveShowControlsFrame,
  SHOW_CONTROLS_MARGIN,
  SHOW_CONTROLS_SIZE,
} from "./mirrorChrome.ts";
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

type Posture = {
  readonly name: string;
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: Insets;
  readonly verticalBarEdge: "none" | "left" | "right";
  readonly pill?: DuoRailRegion;
};

const insets = (top: number, right: number, bottom: number, left = 0): Insets => ({
  top,
  right,
  bottom,
  left,
});

const POSTURES: ReadonlyArray<Posture> = [
  {
    name: "flat with the reported pill",
    window: { width: 951, height: 669 },
    safeArea: insets(0, 84, 34),
    verticalBarEdge: "right",
    pill: { kind: "occlusion", x: 867, y: 0, width: 84, height: 204 },
  },
  {
    // The same posture when UIKit reports the band but not the pill: the
    // handle still starts under the photographed capsule floor.
    name: "flat without a pill report",
    window: { width: 951, height: 669 },
    safeArea: insets(0, 84, 34),
    verticalBarEdge: "right",
  },
  {
    name: "book",
    window: { width: 678, height: 466 },
    safeArea: insets(24, 0, 20, 56),
    verticalBarEdge: "left",
    pill: { kind: "occlusion", x: 0, y: 0, width: 56, height: 180 },
  },
];

function chrome(posture: Posture) {
  return deriveMirrorChrome({
    window: posture.window,
    safeArea: posture.safeArea,
    platform: "ios",
    hinge: null,
    duo: true,
    keyboardReservedHeight: 0,
    metrics: {
      ...posture.window,
      safeArea: posture.safeArea,
      hasHinge: true,
      horizontalSizeClass: posture.window.width >= posture.window.height ? "regular" : "compact",
      verticalSizeClass: posture.window.width >= posture.window.height ? "compact" : "regular",
      verticalBarEdge: posture.verticalBarEdge,
      reservedRegions: posture.pill ? [posture.pill] : [],
    },
  });
}

function pill(posture: Posture): MirrorRect {
  return duoStatusPillFrame({
    ...posture.window,
    safeArea: posture.safeArea,
    reservedRegions: posture.pill ? [posture.pill] : [],
    edge: posture.verticalBarEdge === "left" ? "left" : "right",
  });
}

describe("the Show controls handle", () => {
  test.each(POSTURES)("clears the status pill in $name", (posture) => {
    const plan = chrome(posture);
    const status = pill(posture);
    // A wide band always names a real block, never a zero-height pill.
    expect(status.height).toBeGreaterThan(0);
    const handle = deriveShowControlsFrame({
      window: posture.window,
      rail: plan.sideBar,
      edge: posture.verticalBarEdge === "left" ? "left" : "right",
      top: (plan.sideBarItems?.y ?? posture.safeArea.top) + SHOW_CONTROLS_MARGIN,
    });
    expect(
      overlap(handle, status),
      `handle ${JSON.stringify(handle)} pill ${JSON.stringify(status)}`,
    ).toBe(false);
    expect(handle.y).toBeGreaterThanOrEqual(status.y + status.height + SHOW_CONTROLS_MARGIN);
    expect(handle.width).toBe(SHOW_CONTROLS_SIZE.width);
    expect(handle.height).toBe(SHOW_CONTROLS_SIZE.height);
  });

  test("hugs the rail's edge, growing inward from it", () => {
    const flat = POSTURES[0]!;
    const plan = chrome(flat);
    const handle = deriveShowControlsFrame({
      window: flat.window,
      rail: plan.sideBar,
      edge: "right",
      top: plan.sideBarItems!.y,
    });
    expect(handle.x + handle.width).toBe(
      plan.sideBar!.x + plan.sideBar!.width - SHOW_CONTROLS_MARGIN,
    );

    const book = POSTURES[2]!;
    const bookPlan = chrome(book);
    const bookHandle = deriveShowControlsFrame({
      window: book.window,
      rail: bookPlan.sideBar,
      edge: "left",
      top: bookPlan.sideBarItems!.y,
    });
    expect(bookHandle.x).toBe(bookPlan.sideBar!.x + SHOW_CONTROLS_MARGIN);
  });
});
