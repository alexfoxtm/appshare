/**
 * Vectors for the immersive Mirror: the inset hold keeps everything still across its hide, letting a new
 * window geometry or the keyboard's own edge through. Pure rules; no React,
 * no platform.
 */

import { expect, test } from "vite-plus/test";

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import { MIRROR_HINGE_CLEARANCE, type MirrorHinge } from "./mirrorLayout.ts";
import {
  heldMirrorInsets,
  heldMirrorMetrics,
  mirrorBarsAway,
  mirrorFillBounds,
  mirrorGeometryKey,
  mirrorPictureBottom,
  mirrorPictureRect,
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
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  expect(heldMirrorInsets(hold, hidden)).toEqual({ top: 59, bottom: 34, left: 0, right: 84 });
});

test("the keyboard's edge passes through the hold", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }).bottom).toBe(300);
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }).top).toBe(59);
});

test("a repeat report keeps the hold's identity, so the effect does not loop", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  expect(
    observeInsetHold(hold, {
      geometry: "390x844",
      insets: hidden,
      metrics: null,
      barsHidden: false,
    }),
  ).toBe(hold);
});

test("a new geometry starts over on the values the window really has", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  const rotated = observeInsetHold(hold, {
    geometry: "844x390",
    insets: hidden,
    metrics: null,
    barsHidden: false,
  });
  expect(heldMirrorInsets(rotated, hidden)).toEqual(hidden);
});

test("rotation while the bar stays hidden keeps the picture at the glass", () => {
  const shownHold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  const hiddenHold = observeInsetHold(shownHold, {
    geometry: "390x844",
    insets: hidden,
    metrics: null,
    barsHidden: true,
  });
  expect(mirrorBarsAway(hiddenHold, hidden)).toBe(true);
  // Rotating seeds the hold with the insets the hidden bar already gave up.
  // The hidden fact comes along, so the bottom band must not return.
  const rotated = observeInsetHold(hiddenHold, {
    geometry: "844x390",
    insets: hidden,
    metrics: null,
    barsHidden: true,
  });
  expect(rotated.edges).toEqual(hidden);
  expect(mirrorBarsAway(rotated, hidden)).toBe(true);
  // The bar comes back: the hold follows it in the same geometry.
  const shownAgain = observeInsetHold(rotated, {
    geometry: "844x390",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
  expect(mirrorBarsAway(shownAgain, shown)).toBe(false);
});

test("the picture reaches the glass under an away bar", () => {
  expect(
    mirrorPictureBottom({
      windowHeight: 844,
      keyboardHeight: 0,
      keyboardReservedHeight: 0,
      hingeTop: null,
    }),
  ).toBe(844);
});

test("the IME and a tabletop hinge still shorten the picture", () => {
  expect(
    mirrorPictureBottom({
      windowHeight: 844,
      keyboardHeight: 300,
      keyboardReservedHeight: 300,
      hingeTop: null,
    }),
  ).toBe(544);
  expect(
    mirrorPictureBottom({
      windowHeight: 844,
      keyboardHeight: 0,
      keyboardReservedHeight: 0,
      hingeTop: 500,
    }),
  ).toBe(500);
  expect(
    mirrorPictureBottom({
      windowHeight: 844,
      keyboardHeight: 400,
      keyboardReservedHeight: 400,
      hingeTop: 500,
    }),
  ).toBe(444);
});

test("the picture stays capped for the whole keyboard hide", () => {
  const picture = { x: 0, y: 92, width: 390, height: 600 };
  const base = {
    picture,
    windowHeight: 844,
    hinge: null,
    posture: "flat" as const,
    fill: true,
    barsAway: true,
  };
  // keyboardWillHide zeroes the accepted height while the IME is still drawn;
  // the reserved slot holds the cap until keyboardDidHide.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 0, keyboardReservedHeight: 300 })).toEqual({
    ...picture,
    height: 544 - 92,
  });
  // didHide releases it.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 0, keyboardReservedHeight: 0 })).toEqual({
    ...picture,
    height: 844 - 92,
  });
  // A visible IME caps by its live height too.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 300, keyboardReservedHeight: 300 })).toEqual({
    ...picture,
    height: 544 - 92,
  });
});

test("only Fill takes the glass extension; Fit keeps its planned slot", () => {
  const picture = { x: 0, y: 92, width: 390, height: 600 };
  const base = {
    picture,
    windowHeight: 844,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    hinge: null,
    posture: "flat" as const,
    barsAway: true,
  };
  expect(mirrorPictureRect({ ...base, fill: true })).toEqual({ ...picture, height: 844 - 92 });
  expect(mirrorPictureRect({ ...base, fill: false })).toBe(picture);
  expect(mirrorPictureRect({ ...base, fill: true, barsAway: false })).toBe(picture);
});

test("a laptop hinge caps the extended picture; a book hinge does not", () => {
  const picture = { x: 0, y: 0, width: 844, height: 200 };
  const base = {
    picture,
    windowHeight: 390,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    fill: true,
    barsAway: true,
  };
  const laptopHinge: MirrorHinge = {
    orientation: "horizontal",
    bent: true,
    rect: { x: 0, y: 300, width: 844, height: 12 },
  };
  expect(mirrorPictureRect({ ...base, hinge: laptopHinge, posture: "laptop" })).toEqual({
    ...picture,
    height: 300 - MIRROR_HINGE_CLEARANCE,
  });
  const bookHinge: MirrorHinge = {
    orientation: "vertical",
    bent: true,
    rect: { x: 420, y: 0, width: 12, height: 390 },
  };
  expect(mirrorPictureRect({ ...base, hinge: bookHinge, posture: "book" })).toEqual({
    ...picture,
    height: 390,
  });
});

test("the Duo's Fill bounds keep the rail column and a top strip", () => {
  const picture = { x: 0, y: 92, width: 673, height: 673 };
  const window = { width: 673, height: 841 };
  // No rail, no strip: the whole window is glass.
  expect(mirrorFillBounds({ picture, window, topBar: null, rail: null })).toEqual({
    x: 0,
    y: 0,
    width: 673,
    height: 841,
  });
  // A top strip owns the top edge; the picture already starts below it.
  const topBar = { x: 0, y: 36, width: 673, height: 52 };
  expect(mirrorFillBounds({ picture, window, topBar, rail: null })).toEqual({
    x: 0,
    y: 92,
    width: 673,
    height: 841 - 92,
  });
  // A right rail ends the glass at its left edge.
  const rightRail = { x: 617, y: 0, width: 56, height: 841 };
  expect(
    mirrorFillBounds({
      picture: { ...picture, width: 617 },
      window,
      topBar: null,
      rail: rightRail,
    }),
  ).toEqual({
    x: 0,
    y: 0,
    width: 617,
    height: 841,
  });
  // A left rail starts it at its right edge.
  const leftRail = { x: 0, y: 0, width: 56, height: 841 };
  expect(
    mirrorFillBounds({
      picture: { ...picture, x: 56, width: 617 },
      window,
      topBar: null,
      rail: leftRail,
    }),
  ).toEqual({
    x: 56,
    y: 0,
    width: 673 - 56,
    height: 841,
  });
});

test("Fill takes the Duo glass on every unowned edge of each posture", () => {
  const windowHeight = 841;
  const base = {
    windowHeight,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    fill: true,
    barsAway: true,
  };
  // Bar posture: a vertical crease, no top strip, the rail on the right.
  const barPicture = { x: 20, y: 24, width: 597, height: 700 };
  const barBounds = mirrorFillBounds({
    picture: barPicture,
    window: { width: 673, height: windowHeight },
    topBar: null,
    rail: { x: 617, y: 0, width: 56, height: windowHeight },
  });
  expect(
    mirrorPictureRect({
      ...base,
      picture: barPicture,
      hinge: {
        orientation: "vertical",
        bent: null,
        rect: { x: 336, y: 0, width: 8, height: windowHeight },
      },
      posture: "flat",
      bounds: barBounds,
    }),
  ).toEqual({ x: 0, y: 0, width: 617, height: windowHeight });
  // Hinge posture: the upper pane still reaches the glass sides and top, and
  // stops at the hinge.
  const hingePicture = { x: 20, y: 32, width: 597, height: 300 };
  const hinge = {
    orientation: "horizontal" as const,
    bent: true,
    rect: { x: 0, y: 420, width: 673, height: 12 },
  };
  expect(
    mirrorPictureRect({
      ...base,
      picture: hingePicture,
      hinge,
      posture: "laptop",
      bounds: mirrorFillBounds({
        picture: hingePicture,
        window: { width: 673, height: windowHeight },
        topBar: null,
        rail: null,
      }),
    }),
  ).toEqual({ x: 0, y: 0, width: 673, height: 420 - MIRROR_HINGE_CLEARANCE });
  // Book posture upright keeps the top strip, and reaches the glass below and beside it.
  const bookPicture = { x: 20, y: 92, width: 633, height: 700 };
  expect(
    mirrorPictureRect({
      ...base,
      picture: bookPicture,
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: 336, y: 0, width: 8, height: windowHeight },
      },
      posture: "book",
      bounds: mirrorFillBounds({
        picture: bookPicture,
        window: { width: 673, height: windowHeight },
        topBar: { x: 0, y: 36, width: 673, height: 52 },
        rail: null,
      }),
    }),
  ).toEqual({ x: 0, y: 92, width: 673, height: windowHeight - 92 });
});

test("the hold names the bar away only while it keeps room the window lost", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
  });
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
    barsHidden: false,
  });
  expect(heldMirrorMetrics(hold, withoutBar)).toBe(withBar);
  expect(heldMirrorMetrics(hold, returned)).toBe(returned);
  expect(heldMirrorMetrics(null, withoutBar)).toBe(withoutBar);
});
