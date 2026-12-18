/**
 * Vectors for the immersive Mirror: the inset hold keeps everything still across its hide, letting a new
 * window geometry or the keyboard's own edge through. Pure rules; no React,
 * no platform.
 */

import { expect, test } from "vite-plus/test";

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorHinge } from "./mirrorLayout.ts";
import {
  heldMirrorInsets,
  heldMirrorMetrics,
  mirrorBarsAway,
  mirrorGeometryKey,
  mirrorPictureBottom,
  observeInsetHold,
} from "./mirrorImmersive.ts";

test("a geometry key changes with the window and every hinge fact", () => {
  const hinge: MirrorHinge = {
    orientation: "vertical",
    bent: null,
    rect: { x: 300, y: 0, width: 12, height: 800 },
  };
  const base = mirrorGeometryKey({ width: 390, height: 844, hinge: null });
  expect(mirrorGeometryKey({ width: 390, height: 844, hinge: null })).toBe(base);
  expect(mirrorGeometryKey({ width: 844, height: 390, hinge: null })).not.toBe(base);
  const folded = mirrorGeometryKey({ width: 390, height: 844, hinge });
  expect(folded).not.toBe(base);
  expect(mirrorGeometryKey({ width: 390, height: 844, hinge: { ...hinge, bent: true } })).not.toBe(
    folded,
  );
  expect(
    mirrorGeometryKey({
      width: 390,
      height: 844,
      hinge: { ...hinge, rect: { ...hinge.rect, x: 320 } },
    }),
  ).not.toBe(folded);
  expect(
    mirrorGeometryKey({ width: 390, height: 844, hinge: { ...hinge, orientation: "horizontal" } }),
  ).not.toBe(folded);
});

const shown = { top: 59, bottom: 34, left: 0, right: 84 };
const hidden = { top: 0, bottom: 34, left: 0, right: 0 };

test("the hide keeps the bar's room on every edge it can occupy", () => {
  const hold = observeInsetHold(null, { geometry: "390x844", insets: shown, metrics: null });
  expect(heldMirrorInsets(hold, hidden)).toEqual({ top: 59, bottom: 34, left: 0, right: 84 });
});

test("the keyboard's edge passes through the hold", () => {
  const hold = observeInsetHold(null, { geometry: "390x844", insets: shown, metrics: null });
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }).bottom).toBe(300);
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }).top).toBe(59);
});

test("a repeat report keeps the hold's identity, so the effect does not loop", () => {
  const hold = observeInsetHold(null, { geometry: "390x844", insets: shown, metrics: null });
  expect(observeInsetHold(hold, { geometry: "390x844", insets: hidden, metrics: null })).toBe(hold);
});

test("a new geometry starts over on the values the window really has", () => {
  const hold = observeInsetHold(null, { geometry: "390x844", insets: shown, metrics: null });
  const rotated = observeInsetHold(hold, { geometry: "844x390", insets: hidden, metrics: null });
  expect(heldMirrorInsets(rotated, hidden)).toEqual(hidden);
});

test("the picture reaches the glass under an away bar", () => {
  expect(mirrorPictureBottom({ windowHeight: 844, keyboardHeight: 0, hingeTop: null })).toBe(844);
});

test("the IME and a tabletop hinge still shorten the picture", () => {
  expect(mirrorPictureBottom({ windowHeight: 844, keyboardHeight: 300, hingeTop: null })).toBe(544);
  expect(mirrorPictureBottom({ windowHeight: 844, keyboardHeight: 0, hingeTop: 500 })).toBe(500);
  expect(mirrorPictureBottom({ windowHeight: 844, keyboardHeight: 400, hingeTop: 500 })).toBe(444);
});

test("the hold names the bar away only while it keeps room the window lost", () => {
  const hold = observeInsetHold(null, { geometry: "390x844", insets: shown, metrics: null });
  expect(mirrorBarsAway(hold, shown)).toBe(false);
  expect(mirrorBarsAway(hold, hidden)).toBe(true);
  expect(mirrorBarsAway(null, hidden)).toBe(false);
});

function metrics(safeArea: NativeLayoutMetrics["safeArea"]): NativeLayoutMetrics {
  return {
    width: 390,
    height: 844,
    hasHinge: true,
    horizontalSizeClass: "compact",
    verticalBarEdge: "none",
    safeArea,
    reservedRegions: [],
  };
}

test("the native report is held while the bar is away and followed once it is back", () => {
  const withBar = metrics(shown);
  const withoutBar = metrics(hidden);
  const returned = metrics(shown);
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: withBar,
  });
  expect(heldMirrorMetrics(hold, withoutBar)).toBe(withBar);
  expect(heldMirrorMetrics(hold, returned)).toBe(returned);
  expect(heldMirrorMetrics(null, withoutBar)).toBe(withoutBar);
});
