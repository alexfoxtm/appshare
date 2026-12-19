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
    keyboardOwnsBottom: false,
  });
  expect(heldMirrorInsets(hold, hidden, false)).toEqual({
    top: 59,
    bottom: 34,
    left: 0,
    right: 84,
  });
});

test("the bottom bar room is held too, not only the top and sides", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  // Android's navigation bar hide drops the bottom inset to zero.
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 0 }, false)).toEqual({
    top: 59,
    bottom: 34,
    left: 0,
    right: 84,
  });
});

test("the keyboard's edge passes through the hold", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }, true).bottom).toBe(300);
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }, true).top).toBe(59);
});

test("a keyboard height is never remembered as bar room", () => {
  let hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  hold = observeInsetHold(hold, {
    geometry: "390x844",
    insets: { ...hidden, bottom: 300 },
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: true,
  });
  // While the IME is up the layout reads its edge...
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 300 }, true).bottom).toBe(300);
  hold = observeInsetHold(hold, {
    geometry: "390x844",
    insets: { ...hidden, bottom: 0 },
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: false,
  });
  // ...and once it closes the remembered bottom is the bar's, not the keyboard's.
  expect(heldMirrorInsets(hold, { ...hidden, bottom: 0 }, false).bottom).toBe(34);
});

test("a keyboard dismissed before the first bar report still records the bar's bottom", () => {
  // The keyboard is up on the first observation: only its edge is known.
  const keyboardUp = observeInsetHold(null, {
    geometry: "390x844",
    insets: { ...shown, bottom: 300 },
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: true,
  });
  // It closes with the navigation bar showing: only the bottom moves, and it
  // must still be stored even though the hold's identity does not otherwise change.
  const settled = observeInsetHold(keyboardUp, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  // The bars now hide: the bar's room is still remembered.
  expect(heldMirrorInsets(settled, { ...hidden, bottom: 0 }, false).bottom).toBe(34);
});

test("a bottom that arrives after the first observation is stored", () => {
  // The first report already has the bars hidden but no bottom inset yet.
  const first = observeInsetHold(null, {
    geometry: "390x844",
    insets: { ...shown, bottom: 0 },
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: false,
  });
  // The navigation bar's room arrives later: only the bottom moves.
  const later = observeInsetHold(first, {
    geometry: "390x844",
    insets: { ...shown, bottom: 48 },
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: false,
  });
  expect(heldMirrorInsets(later, { ...hidden, bottom: 0 }, false).bottom).toBe(48);
});

test("a repeat report keeps the hold's identity, so the effect does not loop", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  expect(
    observeInsetHold(hold, {
      geometry: "390x844",
      insets: hidden,
      metrics: null,
      barsHidden: false,
      keyboardOwnsBottom: false,
    }),
  ).toBe(hold);
});

test("a new geometry starts over on the values the window really has", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  const rotated = observeInsetHold(hold, {
    geometry: "844x390",
    insets: hidden,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  expect(heldMirrorInsets(rotated, hidden, false)).toEqual(hidden);
});

test("rotation while the bar stays hidden keeps the picture at the glass", () => {
  const shownHold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
  });
  const hiddenHold = observeInsetHold(shownHold, {
    geometry: "390x844",
    insets: hidden,
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: false,
  });
  expect(mirrorBarsAway(hiddenHold, hidden)).toBe(true);
  // Rotating seeds the hold with the insets the hidden bar already gave up.
  // The hidden fact comes along, so the bottom band must not return.
  const rotated = observeInsetHold(hiddenHold, {
    geometry: "844x390",
    insets: hidden,
    metrics: null,
    barsHidden: true,
    keyboardOwnsBottom: false,
  });
  expect(rotated.edges).toEqual(hidden);
  expect(mirrorBarsAway(rotated, hidden)).toBe(true);
  // The bar comes back: the hold follows it in the same geometry.
  const shownAgain = observeInsetHold(rotated, {
    geometry: "844x390",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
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
    windowWidth: 390,
    windowHeight: 844,
    hinge: null,
    posture: "flat" as const,
    fill: true,
    barsAway: true,
    topStrip: false,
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
    windowWidth: 390,
    windowHeight: 844,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    hinge: null,
    posture: "flat" as const,
    barsAway: true,
    topStrip: false,
  };
  expect(mirrorPictureRect({ ...base, fill: true })).toEqual({ ...picture, height: 844 - 92 });
  expect(mirrorPictureRect({ ...base, fill: false })).toBe(picture);
  expect(mirrorPictureRect({ ...base, fill: true, barsAway: false })).toBe(picture);
});

test("a laptop hinge caps the extended picture; a book hinge does not", () => {
  const picture = { x: 0, y: 0, width: 844, height: 200 };
  const base = {
    picture,
    windowWidth: 844,
    windowHeight: 390,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    fill: true,
    barsAway: true,
    topStrip: false,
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

test("the Duo's Fill bounds keep only the rail column", () => {
  const picture = { x: 0, y: 92, width: 673, height: 673 };
  const window = { width: 673, height: 841 };
  // No rail: the whole window is glass, the top strip included.
  expect(mirrorFillBounds({ picture, window, rail: null })).toEqual({
    x: 0,
    y: 0,
    width: 673,
    height: 841,
  });
  // A right rail ends the glass at its left edge.
  const rightRail = { x: 617, y: 0, width: 56, height: 841 };
  expect(
    mirrorFillBounds({
      picture: { ...picture, width: 617 },
      window,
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
    windowWidth: 673,
    windowHeight,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    fill: true,
    barsAway: true,
    topStrip: false,
  };
  // Bar posture: a vertical crease, no top strip, the rail on the right.
  const barPicture = { x: 20, y: 24, width: 597, height: 700 };
  const barBounds = mirrorFillBounds({
    picture: barPicture,
    window: { width: 673, height: windowHeight },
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
        rail: null,
      }),
    }),
  ).toEqual({ x: 0, y: 0, width: 673, height: 420 - MIRROR_HINGE_CLEARANCE });
  // Book posture upright: the top strip draws over the picture, so Fill reaches
  // the status glass too, and the vertical hinge does not cap the bottom.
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
        rail: null,
      }),
    }),
  ).toEqual({ x: 0, y: 0, width: 673, height: windowHeight });
});

test("the Duo's Fill keeps its top safe area while the keyboard is up", () => {
  const windowHeight = 841;
  const picture = { x: 0, y: 24, width: 617, height: 700 };
  const bounds = mirrorFillBounds({
    picture,
    window: { width: 673, height: windowHeight },
    rail: { x: 617, y: 0, width: 56, height: windowHeight },
  });
  const base = {
    picture,
    windowWidth: 673,
    windowHeight,
    hinge: null,
    posture: "flat" as const,
    fill: true,
    barsAway: true,
    topStrip: false,
    bounds,
  };
  // The IME shrinks the picture from the bottom; the safe top stays.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 300, keyboardReservedHeight: 300 })).toEqual({
    ...bounds,
    y: picture.y,
    height: windowHeight - 300 - picture.y,
  });
  // keyboardWillHide zeroes the accepted height while the IME is still drawn:
  // the reserved slot keeps the same rectangle until didHide.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 0, keyboardReservedHeight: 300 })).toEqual({
    ...bounds,
    y: picture.y,
    height: windowHeight - 300 - picture.y,
  });
  // didHide gives the glass back.
  expect(mirrorPictureRect({ ...base, keyboardHeight: 0, keyboardReservedHeight: 0 })).toEqual(
    bounds,
  );
});

test("beside the top strip Fill takes the side glass; a vertical bar keeps its rail", () => {
  // A landscape phone: the strip spans the window, the picture slot sits
  // inside the horizontal safe area.
  const picture = { x: 47, y: 60, width: 750, height: 253 };
  const base = {
    picture,
    windowWidth: 844,
    windowHeight: 390,
    keyboardHeight: 0,
    keyboardReservedHeight: 0,
    hinge: null,
    posture: "flat" as const,
    fill: true,
    barsAway: true,
  };
  expect(mirrorPictureRect({ ...base, topStrip: true })).toEqual({
    x: 0,
    y: 60,
    width: 844,
    height: 330,
  });
  // The Duo's vertical bar is a real column: the picture stops at the rail.
  expect(mirrorPictureRect({ ...base, topStrip: false })).toEqual({ ...picture, height: 330 });
});

test("without a hold the window's insets pass through, keyboard edge included", () => {
  expect(heldMirrorInsets(null, shown, false)).toEqual(shown);
  expect(heldMirrorInsets(null, { ...hidden, bottom: 300 }, true)).toEqual({
    ...hidden,
    bottom: 300,
  });
});

test("the hold names the bar away only while it keeps room the window lost", () => {
  const hold = observeInsetHold(null, {
    geometry: "390x844",
    insets: shown,
    metrics: null,
    barsHidden: false,
    keyboardOwnsBottom: false,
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
    keyboardOwnsBottom: false,
  });
  expect(heldMirrorMetrics(hold, withoutBar)).toBe(withBar);
  expect(heldMirrorMetrics(hold, returned)).toBe(returned);
  expect(heldMirrorMetrics(null, withoutBar)).toBe(withoutBar);
});
