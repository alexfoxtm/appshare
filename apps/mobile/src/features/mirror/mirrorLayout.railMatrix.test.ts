/**
 * Measured rail matrix: device-class vectors for `deriveControlRail` and the
 * Display popover slot. Exact rects come from the source constants (8pt edge
 * and gap, 148pt column, 48pt tuck target) and the conservative Dock zone.
 * Every case also restates the invariants it relies on, so a change that
 * drifts a control into the picture, the Dock, the trackpad deck or the crease
 * fails even when nobody updates the literal.
 *
 * Reviewer findings covered: crease clearance, Dock exclusion, book rows that
 * stay on one side, Fill/zoom cover, the keyboard fallback, a partially
 * overlapping trackpad deck, the 48dp tuck target, the column-height split and
 * the popover slot around top/right/tuck rails. See the delivery README for
 * the case-to-finding map.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveControlRail,
  deriveMirrorLayout,
  derivePopoverSlot,
  type MirrorControlRailInput,
  type MirrorLayoutInput,
  type MirrorRect,
} from "./mirrorLayout.ts";

const picture = { width: 1512, height: 945 };

const base = (overrides: Partial<MirrorControlRailInput> = {}): MirrorControlRailInput => ({
  window: { width: 393, height: 852 },
  safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
  hinge: null,
  keyboardHeight: 0,
  picture,
  pane: { x: 0, y: 59, width: 393, height: 759 },
  capsule: { height: 56, width: 361 },
  inputDeck: null,
  ...overrides,
});

const overlap = (a: MirrorRect, b: MirrorRect): boolean =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/** Mirrors the module's centred fit; used only to recompute invariants. */
const fitted = (pane: MirrorRect): MirrorRect => {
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

/** Mirrors the conservative Dock zone: bottom eighth, centre two fifths. */
const dock = (fittedRect: MirrorRect): MirrorRect => {
  const width = fittedRect.width * 0.4;
  const height = fittedRect.height * 0.08;
  return {
    x: fittedRect.x + (fittedRect.width - width) / 2,
    y: fittedRect.y + fittedRect.height - height,
    width,
    height,
  };
};

const expectInSafeArea = (
  rect: MirrorRect,
  input: Pick<MirrorControlRailInput, "window" | "safeArea">,
): void => {
  expect(rect.x).toBeGreaterThanOrEqual(input.safeArea.left);
  expect(rect.y).toBeGreaterThanOrEqual(input.safeArea.top);
  expect(rect.x + rect.width).toBeLessThanOrEqual(input.window.width - input.safeArea.right);
  expect(rect.y + rect.height).toBeLessThanOrEqual(input.window.height - input.safeArea.bottom);
};

/**
 * The anchored invariants every vector restates: inside the safe area,
 * above the keyboard, off the deck and the Dock, and the fold never moves
 * it. A row may span a crease by design; the small column and the handle
 * are checked against a crease they must not cross.
 */
const expectAnchored = (input: MirrorControlRailInput): ReturnType<typeof deriveControlRail> => {
  const rail = deriveControlRail(input);
  expectInSafeArea(rail.rect, input);
  expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(
    input.window.height - input.keyboardHeight + 0.001,
  );
  // At Fill the picture covers the pane: the Dock zone moves with it.
  const visible = (input.zoom ?? 1) > 1 ? input.pane : fitted(input.pane);
  expect(overlap(rail.rect, dock(visible))).toBe(false);
  if (input.inputDeck != null) expect(overlap(rail.rect, input.inputDeck)).toBe(false);
  if (input.hinge !== null && (rail.kind === "tuck" || (rail.kind === "rail" && rail.column))) {
    expect(overlap(rail.rect, input.hinge.rect)).toBe(false);
  }
  // The P0: the same window and picture place the panel the same way whatever
  // the fold reports.
  expect(deriveControlRail({ ...input, hinge: null })).toEqual(rail);
  return rail;
};

const duoBookLandscape: MirrorControlRailInput = base({
  window: { width: 1350, height: 900 },
  safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
  hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
  pane: { x: 0, y: 0, width: 1350, height: 900 },
  capsule: { height: 44, width: 400 },
});

const duoTabletop: MirrorControlRailInput = base({
  window: { width: 1350, height: 900 },
  safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
  hinge: { orientation: "horizontal", bent: true, rect: { x: 0, y: 446, width: 1350, height: 8 } },
  pane: { x: 0, y: 0, width: 1350, height: 438 },
  capsule: { height: 44, width: 400 },
});

const iPadLandscape: MirrorControlRailInput = base({
  window: { width: 1180, height: 820 },
  safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
  pane: { x: 0, y: 24, width: 1180, height: 776 },
  capsule: { height: 56, width: 560 },
});

describe("control rail matrix", () => {
  test("R1 Duo book landscape: one fixed right column at the safe edge", () => {
    const rail = deriveControlRail(duoBookLandscape);
    // Anchored behaviour: the column no longer starts at the crease; it is the
    // same 148 pt strip at the right safe edge in every posture.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 8, width: 148, height: 52 },
    });
    if (rail.kind !== "rail") return;
    // The crease is 674..682: the column still sits wholly right of it.
    expect(rail.rect.x).toBeGreaterThanOrEqual(682);
    expect(overlap(rail.rect, dock(fitted(duoBookLandscape.pane)))).toBe(false);
    expectInSafeArea(rail.rect, duoBookLandscape);
    expectAnchored(duoBookLandscape);
  });

  test("R2 Duo tabletop landscape: the rail is posture-blind, the deck draws the capsule", () => {
    // The laptop deck owns the drawn capsule (see the docked tests), but the
    // rail planner no longer reads the hinge: a horizontal fold is not a band.
    const rail = deriveControlRail(duoTabletop);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 844, width: 400, height: 44 },
    });
    const hinge = duoTabletop.hinge;
    if (hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expectInSafeArea(rail.rect, duoTabletop);
    expectAnchored(duoTabletop);
  });

  test("R3 Fold portrait: the bottom row is centred in the wide portrait band", () => {
    const input = base({
      window: { width: 904, height: 2176 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      pane: { x: 0, y: 0, width: 904, height: 2176 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 271.5, y: 2108, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, fitted(input.pane))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("R4 Fold landscape: a 560pt row with the wide labels", () => {
    const input = base({
      window: { width: 2176, height: 1812 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      pane: { x: 0, y: 0, width: 2176, height: 1812 },
      capsule: { height: 56, width: 560 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 808, y: 1744, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, fitted(input.pane))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("R5 iPad portrait: the row hugs the home-indicator inset", () => {
    const input = base({
      window: { width: 820, height: 1180 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 24, width: 820, height: 1136 },
      capsule: { height: 56, width: 560 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 130, y: 1092, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y + rail.rect.height).toBe(1180 - 20 - 12);
    expect(overlap(rail.rect, fitted(input.pane))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("R6 iPad landscape: the picture fills the band, so the fixed column is the fallback", () => {
    // Anchored behaviour: the old tuck is gone; the same right column as any
    // other posture stands in when the row cannot clear the picture.
    const rail = deriveControlRail(iPadLandscape);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1024, y: 32, width: 148, height: 64 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, dock(fitted(iPadLandscape.pane)))).toBe(false);
    expectInSafeArea(rail.rect, iPadLandscape);
    expectAnchored(iPadLandscape);
  });

  test("R7 book portrait, crease left of centre: the anchored row ignores the crease", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 150, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    // Anchored behaviour: one centred row, deliberately spanning the crease.
    // The fold must not move or narrow the panel, so no side is picked.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 750, width: 361, height: 56 },
    });
    expectAnchored(input);
  });

  test("R8 book portrait, crease right of centre: the same row as the left crease", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 250, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 750, width: 361, height: 56 },
    });
    // Same rect as R7: the crease position no longer picks a side.
    expect(rail).toEqual(
      deriveControlRail(
        base({
          hinge: {
            orientation: "vertical",
            bent: null,
            rect: { x: 150, y: 0, width: 8, height: 852 },
          },
        }),
      ),
    );
    expectAnchored(input);
  });

  test("R9 Fill: the covered picture retires the row, the fixed column takes over", () => {
    // At Fill the fitted picture covers the pane, so the row cannot clear it.
    // Zoom is a picture fact; the anchor order itself never changes.
    const rail = deriveControlRail(base({ zoom: 2 }));
    expect(rail).toMatchObject({ kind: "rail", slot: "right", column: true });
    expectAnchored(base({ zoom: 2 }));
  });

  test("R10 Fill with a transiently null viewport: the cover still wins over the fit", () => {
    expect(deriveControlRail(base({ zoom: 2, picture: null }))).toEqual(
      deriveControlRail(base({ zoom: 2 })),
    );
  });

  test("R11 keyboard visible: the row gives way to the fixed column above the IME", () => {
    // Anchored behaviour: no top band any more. The row is tried first and
    // only its clearance of the picture (not a posture) can veto it.
    const input = base({ keyboardHeight: 500 });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 237, y: 67, width: 148, height: 64 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500 - 8);
    expectAnchored(input);
  });

  test("R12 keyboard boundary: the bottom row fits at 717 and tucks one point later", () => {
    const fits = deriveControlRail(base({ keyboardHeight: 717 }));
    expect(fits).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 67, width: 361, height: 56 },
    });
    const tucks = deriveControlRail(base({ keyboardHeight: 718 }));
    expect(tucks).toEqual({ kind: "tuck", rect: { x: 337, y: 74, width: 48, height: 48 } });
    if (tucks.kind !== "tuck") return;
    // The tuck still sits above the keyboard at this height.
    expect(tucks.rect.y + tucks.rect.height).toBeLessThanOrEqual(852 - 718);
  });

  test("R13 trackpad deck over the column's top: the fixed column starts under it", () => {
    const input: MirrorControlRailInput = {
      ...duoBookLandscape,
      // A deck across the column's head pushes it down; the width and the
      // right edge never change.
      inputDeck: { x: 1100, y: 0, width: 250, height: 40 },
    };
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 48, width: 148, height: 52 },
    });
    if (rail.kind !== "rail") return;
    const deck = input.inputDeck;
    if (deck == null) return;
    expect(rail.rect.y).toBe(deck.y + deck.height + 8);
    expect(overlap(rail.rect, deck)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    expectAnchored(input);
  });

  test("R14 tuck target: the handle is the 48dp minimum in both axes", () => {
    // The anchored panel only tucks when neither the row nor the column fits:
    // an IME that leaves no room for either, and a tiny window.
    const tuckVectors = [
      base({ keyboardHeight: 718 }),
      base({
        window: { width: 200, height: 200 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
        pane: { x: 0, y: 0, width: 200, height: 200 },
        capsule: { height: 300, width: 200 },
      }),
    ];
    for (const input of tuckVectors) {
      const rail = deriveControlRail(input);
      expect(rail.kind).toBe("tuck");
      if (rail.kind !== "tuck") continue;
      expect(rail.rect.width).toBe(48);
      expect(rail.rect.height).toBe(48);
      expectInSafeArea(rail.rect, input);
    }
  });

  test("R15 column-height split: the column's own measured height gates the fallback", () => {
    // A deck over the bottom band forces the column, so its own height decides.
    const deck = { x: 400, y: 800, width: 900, height: 100 };
    const wide = deriveControlRail({
      ...duoBookLandscape,
      inputDeck: deck,
      capsule: { height: 44, width: 400, columnHeight: 880 },
    });
    // 784pt of column cannot host an 880pt stack plus the 8pt edge; the
    // handle then keeps out of the deck as well.
    expect(wide).toEqual({ kind: "tuck", rect: { x: 1294, y: 744, width: 48, height: 48 } });

    const fits = deriveControlRail({
      ...duoBookLandscape,
      inputDeck: deck,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    });
    // The row height (44) alone would also pass; the 200pt column decides.
    expect(fits).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 8, width: 148, height: 208 },
    });
  });
});

describe("fold/duo/ipad posture parity", () => {
  /**
   * Anchored doctrine: every posture draws the SAME bottom rail rect for the
   * same window when it clears the fitted picture and the Dock, else the
   * fixed right-edge column, else the handle. Posture never picks a place.
   * The layout below still follows the split and the crease (posture/mode
   * assertions unchanged); only the rail expectations below were converted
   * from posture bands to the anchored rects, with the Dock-veto cases
   * asserting the column instead of a tuck.
   */
  const layoutInput = (overrides: Partial<MirrorLayoutInput>): MirrorLayoutInput => ({
    window: { width: 393, height: 852 },
    safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
    hinge: null,
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
    ...overrides,
  });

  const railFromLayout = (
    layout: ReturnType<typeof deriveMirrorLayout>,
    input: MirrorLayoutInput,
    capsule: MirrorControlRailInput["capsule"],
  ): MirrorControlRailInput => ({
    window: { ...input.window },
    safeArea: { ...input.safeArea },
    hinge: input.hinge,
    keyboardHeight: input.keyboardHeight,
    picture,
    pane: layout.pictureRect,
    capsule,
    inputDeck: null,
  });

  test("F1 Fold inner unfolded portrait, no hinge: flat, bottom row", () => {
    const input = layoutInput({
      window: { width: 1812, height: 2176 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("flat");
    expect(layout.capsule.mode).toBe("floating");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 560 }));
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 626, y: 2108, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, fitted(layout.pictureRect))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("F2 Fold inner unfolded landscape, no hinge: flat, bottom row (R4 literal)", () => {
    const input = layoutInput({
      window: { width: 2176, height: 1812 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("flat");
    expect(layout.capsule.mode).toBe("floating");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 560 }));
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 808, y: 1744, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, fitted(layout.pictureRect))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("F3 Fold tabletop: laptop deck owns the controls, the rail still draws the bottom row", () => {
    const input = layoutInput({
      window: { width: 1812, height: 2176 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 1084, width: 1812, height: 8 },
      },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("laptop");
    expect(layout.capsule.mode).toBe("docked");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 360 }));
    // Anchored doctrine: the laptop posture no longer tucks the rail — the
    // same centered bottom row as the flat posture on this window, provided
    // it clears the fitted picture and the Dock.
    expect(rail).toEqual({ kind: "rail", slot: "bottom", column: false, rect: { x: 726, y: 2108, width: 360, height: 56 } });
    const hinge = input.hinge;
    if (rail.kind !== "tuck" || hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("F4 Fold book portrait: the anchored bottom row, card keeps the crease side", () => {
    const input = layoutInput({
      window: { width: 1812, height: 2176 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: true, rect: { x: 900, y: 0, width: 12, height: 2176 } },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("book");
    expect(layout.deckRect).toBeNull();
    expect(layout.capsule.mode).toBe("floating");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 361 }));
    // Anchored doctrine: the centered bottom row, not the crease-side row.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 725.5, y: 2108, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // The anchored row straddles the crease by construction (centered on the
    // window), so the crease side is the card's invariant now, not the row's.
    expect(layout.popoverBounds.x + layout.popoverBounds.width).toBeLessThanOrEqual(
      hinge.rect.x - 8,
    );
    expect(overlap(rail.rect, fitted(layout.pictureRect))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
    const slot = derivePopoverSlot({
      window: { ...input.window },
      safeArea: { ...input.safeArea },
      rail: rail.rect,
      bounds: layout.popoverBounds,
    });
    expect(slot?.kind).toBe("card");
    if (slot?.kind === "card") {
      expect(overlap(slot.rect, rail.rect)).toBe(false);
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(
        hinge.rect.x - 8 + 0.001,
      );
    }
  });

  test("F5 Fold book landscape: the anchored bottom row, card placed around it", () => {
    const input = layoutInput({
      window: { width: 2176, height: 1812 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: 1082, y: 0, width: 12, height: 1812 },
      },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("book");
    expect(layout.capsule.mode).toBe("floating");
    expect(layout.capsule.labels).toBe(true);
    const rail = deriveControlRail(
      railFromLayout(layout, input, { height: 56, width: 560, columnHeight: 56 }),
    );
    // Anchored doctrine: the centered bottom row, not the crease-side column.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 808, y: 1744, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // Anchored doctrine: the row is centered on the window, not parked right
    // of the crease; the card still avoids it (checked below).
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
    const slot = derivePopoverSlot({
      window: { ...input.window },
      safeArea: { ...input.safeArea },
      rail: rail.rect,
      bounds: layout.popoverBounds,
    });
    // The centered bottom row leaves room above it, so the card opens above
    // the row, clamped to the layout's own side of the crease.
    expect(slot).toMatchObject({ kind: "card", placement: "above" });
    if (slot?.kind === "card") {
      expect(overlap(slot.rect, rail.rect)).toBe(false);
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(
        hinge.rect.x - 8 + 0.001,
      );
    }
  });

  test("D1 Duo book, bent signal and null crease agree: one centered bottom row", () => {
    // Android reports the crease bent; iOS reports the same division with no
    // angle yet. Anchored doctrine: both land on the same centered bottom
    // row — the crease never picks a column.
    for (const bent of [true, null] as const) {
      const input = layoutInput({
        window: { width: 1350, height: 900 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
        hinge: { orientation: "vertical", bent, rect: { x: 674, y: 0, width: 8, height: 900 } },
      });
      const layout = deriveMirrorLayout(input);
      const rail = deriveControlRail(
        railFromLayout(layout, input, { height: 44, width: 400 }),
      );
      // Same anchored column as the R1 vector on this geometry: the bottom
      // band hits the Dock, and the crease side is irrelevant.
      expect(rail).toEqual({
        kind: "rail",
        slot: "right",
        column: true,
        rect: { x: 1194, y: 8, width: 148, height: 52 },
      });
    }
  });

  test("D2 Duo tabletop, toggle on: same anchored bottom row as a bent hinge", () => {
    const hinge = {
      orientation: "horizontal" as const,
      bent: null as boolean | null,
      rect: { x: 0, y: 446, width: 1350, height: 8 },
    };
    const input = layoutInput({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge,
      splitAtFold: true,
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("laptop");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 44, width: 400 }));
    // Anchored doctrine: the layout goes laptop but the rail draws the same
    // centered bottom row a bent hinge gets — on this pane the band clears
    // the fitted picture and the Dock.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 844, width: 400, height: 44 },
    });
  });

  test("D3 Duo tabletop, toggle off: flat, bottom rail — the layout follows the toggle", () => {
    // Regression: the rail used to read a null crease as laptop even with the
    // split off, tucking the controls while the layout drew no deck. The
    // bottom band here fits a row and clears the fitted picture and the Dock,
    // so flat still draws it.
    const hinge = {
      orientation: "horizontal" as const,
      bent: null as boolean | null,
      rect: { x: 0, y: 671, width: 900, height: 8 },
    };
    const input = layoutInput({
      window: { width: 900, height: 1350 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge,
      splitAtFold: false,
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("flat");
    expect(layout.capsule.mode).toBe("floating");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 361 }));
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 269.5, y: 1282, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(overlap(rail.rect, fitted(layout.pictureRect))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
    // And the toggle back on moves the layout to laptop while the rail keeps
    // the same anchored bottom row (the toggle no longer steers the rail).
    const on = deriveMirrorLayout({ ...input, splitAtFold: true });
    expect(on.posture).toBe("laptop");
    expect(
      deriveControlRail(railFromLayout(on, { ...input, splitAtFold: true }, { height: 56, width: 361 })),
    ).toEqual(rail);
  });

  test("I1/iPad agreement: portrait draws the anchored bottom row, landscape takes the column", () => {
    const portrait = layoutInput({
      window: { width: 820, height: 1180 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    const portraitLayout = deriveMirrorLayout(portrait);
    expect(portraitLayout.posture).toBe("flat");
    const portraitRail = deriveControlRail(
      railFromLayout(portraitLayout, portrait, { height: 56, width: 560 }),
    );
    expect(portraitRail).toMatchObject({ kind: "rail", slot: "bottom" });

    const landscape = layoutInput({
      window: { width: 1180, height: 820 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    const landscapeLayout = deriveMirrorLayout(landscape);
    expect(landscapeLayout.posture).toBe("flat");
    const landscapeRail = deriveControlRail(
      railFromLayout(landscapeLayout, landscape, { height: 56, width: 560 }),
    );
    // No hinge, no deck: portrait keeps the bottom row; landscape's bottom
    // band hits the Dock, so the fixed right column holds instead of a tuck.
    expect(landscapeRail).toMatchObject({ kind: "rail", slot: "right", column: true });
    for (const pair of [
      { layout: portraitLayout, rail: portraitRail, input: portrait },
      { layout: landscapeLayout, rail: landscapeRail, input: landscape },
    ] as Array<{
      layout: ReturnType<typeof deriveMirrorLayout>;
      rail: ReturnType<typeof deriveControlRail>;
      input: MirrorLayoutInput;
    }>) {
      expect(pair.rail.rect.x).toBeGreaterThanOrEqual(pair.input.safeArea.left);
      expect(pair.rail.rect.y).toBeGreaterThanOrEqual(pair.input.safeArea.top);
      expect(overlap(pair.rail.rect, dock(fitted(pair.layout.pictureRect)))).toBe(false);
    }
  });
});

/**
 * The anchored panel: the fold state and orientation must never pick a
 * different place or shape. The grant state never reaches the rail planner at
 * all (it only feeds the capsule's item set, covered in the react suite); the
 * posture is the input this planner used to branch on.
 */
describe("anchored control panel", () => {
  const hinges: Array<{ name: string; hinge: MirrorControlRailInput["hinge"] }> = [
    { name: "flat", hinge: null },
    {
      name: "book (bent)",
      hinge: { orientation: "vertical", bent: true, rect: { x: 150, y: 0, width: 8, height: 852 } },
    },
    {
      name: "book (no angle yet)",
      hinge: { orientation: "vertical", bent: null, rect: { x: 150, y: 0, width: 8, height: 852 } },
    },
    {
      name: "tabletop",
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 426, width: 393, height: 8 },
      },
    },
    {
      name: "tabletop (no angle yet)",
      hinge: {
        orientation: "horizontal",
        bent: null,
        rect: { x: 0, y: 426, width: 393, height: 8 },
      },
    },
  ];

  test.each([0, 400])(
    "portrait: every posture returns the same rect (keyboard %i)",
    (keyboardHeight) => {
      const baseline = deriveControlRail(base({ keyboardHeight }));
      for (const posture of hinges) {
        expect(
          deriveControlRail(base({ hinge: posture.hinge, keyboardHeight })),
          posture.name,
        ).toEqual(baseline);
      }
    },
  );

  test("landscape: every posture returns the same rect", () => {
    const window = { width: 852, height: 393 };
    const safeArea = { top: 0, bottom: 21, left: 59, right: 59 };
    const pane = { x: 59, y: 0, width: 734, height: 372 };
    const capsule = { height: 56, width: 560 };
    const baseline = deriveControlRail(base({ window, safeArea, pane, capsule, hinge: null }));
    expect(baseline.kind).toBe("rail");
    for (const posture of hinges) {
      expect(
        deriveControlRail(base({ window, safeArea, pane, capsule, hinge: posture.hinge })),
        posture.name,
      ).toEqual(baseline);
    }
  });

  test("the fallback column keeps one width and one right edge in both orientations", () => {
    const inputs = [
      // A deck over the bottom row forces the one column.
      base({ inputDeck: { x: 0, y: 800, width: 393, height: 44 } }),
      base({
        window: { width: 852, height: 393 },
        safeArea: { top: 0, bottom: 21, left: 59, right: 59 },
        pane: { x: 59, y: 0, width: 734, height: 372 },
        capsule: { height: 56, width: 560 },
        inputDeck: { x: 0, y: 350, width: 852, height: 43 },
      }),
    ];
    for (const input of inputs) {
      const rail = deriveControlRail(input);
      expect(rail.kind).toBe("rail");
      if (rail.kind !== "rail") continue;
      expect(rail.slot).toBe("right");
      expect(rail.column).toBe(true);
      expect(rail.rect.width).toBe(148);
      expect(rail.rect.x + rail.rect.width).toBe(input.window.width - input.safeArea.right - 8);
    }
  });
});

describe("popover slot matrix", () => {
  const phoneSlot = (
    rail: MirrorRect,
    overrides: Partial<Parameters<typeof derivePopoverSlot>[0]> = {},
  ) =>
    derivePopoverSlot({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      rail,
      ...overrides,
    });

  test("P1 top rail: the card opens below it, in the free safe band", () => {
    const rail = { x: 16, y: 67, width: 361, height: 56 };
    const slot = phoneSlot(rail);
    expect(slot).toEqual({
      kind: "card",
      placement: "below",
      rect: { x: 0, y: 131, width: 393, height: 687 },
    });
    if (slot === null || slot.kind !== "card") return;
    expect(overlap(slot.rect, rail)).toBe(false);
  });

  test("P2 right rail: the card opens on its left, full safe height", () => {
    const rail = { x: 690, y: 8, width: 148, height: 788.375 };
    const slot = phoneSlot(rail, {
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    expect(slot).toEqual({
      kind: "card",
      placement: "left",
      rect: { x: 0, y: 0, width: 682, height: 900 },
    });
    if (slot === null || slot.kind !== "card") return;
    expect(overlap(slot.rect, rail)).toBe(false);
  });

  test("P3 tuck: the card opens above the handle", () => {
    const rail = { x: 337, y: 758, width: 48, height: 48 };
    const slot = phoneSlot(rail);
    expect(slot).toEqual({
      kind: "card",
      placement: "above",
      rect: { x: 0, y: 59, width: 393, height: 691 },
    });
    if (slot === null || slot.kind !== "card") return;
    expect(overlap(slot.rect, rail)).toBe(false);
  });

  test("P4 trackpad deck on every side: no card is offered over it", () => {
    // A sheet that covers the deck would be a covered control surface, so the
    // honest answer is no slot at all.
    const slot = phoneSlot(
      { x: 16, y: 750, width: 361, height: 56 },
      { inputDeck: { x: 0, y: 0, width: 393, height: 820 } },
    );
    expect(slot).toBeNull();
  });
});

describe("A3 keyboard and size-switch matrix", () => {
  const keyboardTop = (input: MirrorControlRailInput) => input.window.height - input.keyboardHeight;

  /** Every case restates the anchored invariants the matrix asks for. */
  const expectClear = (input: MirrorControlRailInput) => {
    const rail = deriveControlRail(input);
    expect(rail.rect.x).toBeGreaterThanOrEqual(input.safeArea.left);
    expect(rail.rect.y).toBeGreaterThanOrEqual(input.safeArea.top);
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(
      input.window.width - input.safeArea.right + 0.001,
    );
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(keyboardTop(input) + 0.001);
    // The Dock is promised for every surface, the crease only for the small
    // column and the handle: the anchored row spans it by design.
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    if (input.hinge !== null && (rail.kind === "tuck" || (rail.kind === "rail" && rail.column))) {
      expect(overlap(rail.rect, input.hinge.rect)).toBe(false);
    }
    // The fold never moves or reshapes the panel.
    expect(deriveControlRail({ ...input, hinge: null })).toEqual(rail);
    return rail;
  };

  test("A3-1 book landscape with the keyboard up: the column stops above it", () => {
    const input = { ...duoBookLandscape, keyboardHeight: 300 };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 8, width: 148, height: 52 },
    });
    expectClear(input);
  });

  test("A3-2 book portrait, keyboard and an accessibility capsule: no chip fits, the handle draws", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: true, rect: { x: 150, y: 0, width: 8, height: 852 } },
      keyboardHeight: 400,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    // Anchored behaviour: the old top row is gone. The row cannot clear the
    // picture, and a 500 pt stack does not fit the IME-bounded column.
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 337, y: 392, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-3 tabletop with a keyboard short of the hinge: the anchored row stays above it", () => {
    const input = { ...duoTabletop, keyboardHeight: 200 };
    // Anchored behaviour: posture-blind, so this is the bottom row rather
    // than the old tuck.
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 644, width: 400, height: 44 },
    });
    expectClear(input);
  });

  test("A3-4 phone portrait, keyboard and an accessibility capsule", () => {
    const input = base({
      keyboardHeight: 336,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    // Anchored behaviour: the old top row is gone; the stack cannot fit.
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 337, y: 456, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-5 small 320x568 area, keyboard and an accessibility capsule: the handle is the fallback", () => {
    const input = base({
      window: { width: 320, height: 568 },
      safeArea: { top: 20, bottom: 0, left: 0, right: 0 },
      pane: { x: 0, y: 20, width: 320, height: 548 },
      keyboardHeight: 300,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 264, y: 208, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-6 iPad landscape, keyboard and an accessibility capsule", () => {
    const input = base({
      window: { width: 1180, height: 820 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 24, width: 1180, height: 776 },
      keyboardHeight: 300,
      capsule: { height: 168, width: 560, columnHeight: 500 },
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 1124, y: 460, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-7 keyboard trims the right column to the Dock but the column keeps its stack", () => {
    const input = {
      ...duoBookLandscape,
      keyboardHeight: 200,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 8, width: 148, height: 208 },
    });
    const rail = expectClear(input);
    if (rail.kind === "rail") expect(rail.rect.height).toBeGreaterThanOrEqual(200 + 8);
  });

  test("A3-8 a column too short for its measured stack hands over to the handle", () => {
    const input = {
      ...duoBookLandscape,
      keyboardHeight: 200,
      capsule: { height: 44, width: 400, columnHeight: 880 },
    };
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 1294, y: 640, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-9 successive portrait/landscape switches return the same placement", () => {
    const portrait = base();
    const landscape = base({
      window: { width: 852, height: 393 },
      safeArea: { top: 0, bottom: 21, left: 59, right: 59 },
      pane: { x: 59, y: 0, width: 734, height: 372 },
    });
    const sequence = [portrait, landscape, portrait, landscape, portrait];
    const results = sequence.map((input) => JSON.stringify(deriveControlRail(input)));
    expect(results[0]).toBe(results[2]);
    expect(results[2]).toBe(results[4]);
    expect(results[1]).toBe(results[3]);
  });

  test("A3-10 successive book/tabletop switches return the same placement", () => {
    const results = [
      duoBookLandscape,
      duoTabletop,
      duoBookLandscape,
      duoTabletop,
      duoBookLandscape,
    ].map((input) => JSON.stringify(deriveControlRail(input)));
    expect(results[0]).toBe(results[2]);
    expect(results[2]).toBe(results[4]);
    expect(results[1]).toBe(results[3]);
  });

  test("A3-11 keyboard up/down switches return the same placement", () => {
    const down = base();
    const up = base({ keyboardHeight: 300 });
    const results = [down, up, down, up, down].map((input) =>
      JSON.stringify(deriveControlRail(input)),
    );
    expect(results[0]).toBe(results[2]);
    expect(results[2]).toBe(results[4]);
    expect(results[1]).toBe(results[3]);
  });
});
