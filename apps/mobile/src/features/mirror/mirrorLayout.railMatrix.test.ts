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
  test("R1 Duo book landscape: one right column, clear of crease, Dock and safe edge", () => {
    const rail = deriveControlRail(duoBookLandscape);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 690, y: 8, width: 148, height: 788.375 },
    });
    if (rail.kind !== "rail") return;
    // The crease is 674..682; the column starts one 8pt gap to its right.
    expect(rail.rect.x).toBe(682 + 8);
    // The column is an overlay on the picture's right edge (the source does
    // not promise picture clearance here), but never the Dock.
    // 788.375, not 884: the column bottom stops 8pt above the Dock zone.
    expect(overlap(rail.rect, dock(fitted(duoBookLandscape.pane)))).toBe(false);
    expectInSafeArea(rail.rect, duoBookLandscape);
  });

  test("R2 Duo tabletop landscape: the laptop deck owns the controls, the rail tucks", () => {
    const rail = deriveControlRail(duoTabletop);
    expect(rail).toEqual({ kind: "tuck", rect: { x: 1294, y: 840, width: 48, height: 48 } });
    const hinge = duoTabletop.hinge;
    if (rail.kind !== "tuck" || hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expectInSafeArea(rail.rect, duoTabletop);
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

  test("R6 iPad landscape: a picture that fills the band pushes the rail to the tuck", () => {
    const rail = deriveControlRail(iPadLandscape);
    expect(rail).toEqual({ kind: "tuck", rect: { x: 1124, y: 740, width: 48, height: 48 } });
    if (rail.kind !== "tuck") return;
    // The handle is an overlay on the picture by design; it keeps out of the Dock.
    expect(overlap(rail.rect, dock(fitted(iPadLandscape.pane)))).toBe(false);
    expectInSafeArea(rail.rect, iPadLandscape);
  });

  test("R7 book portrait, crease left of centre: the row stays left of the crease", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 150, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 8, y: 750, width: 134, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // 134 = the left side's width (150) minus both 8pt edges.
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(hinge.rect.x);
  });

  test("R8 book portrait, crease right of centre: the row stays right of the crease", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 250, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 266, y: 750, width: 119, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    expect(rail.rect.x).toBeGreaterThanOrEqual(hinge.rect.x + hinge.rect.width);
  });

  test("R9 Fill: zoom above 1 covers the pane, so no bottom rail is claimed", () => {
    const rail = deriveControlRail(base({ zoom: 2 }));
    expect(rail).toEqual({ kind: "tuck", rect: { x: 337, y: 758, width: 48, height: 48 } });
  });

  test("R10 Fill with a transiently null viewport: the cover still wins over the fit", () => {
    const rail = deriveControlRail(base({ zoom: 2, picture: null }));
    expect(rail).toEqual({ kind: "tuck", rect: { x: 337, y: 758, width: 48, height: 48 } });
  });

  test("R11 keyboard visible, top band free: the rail moves to the top", () => {
    const input = base({ keyboardHeight: 500 });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 16, y: 67, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500 - 8);
  });

  test("R12 keyboard boundary: the top row fits at 721 and tucks one point later", () => {
    const fits = deriveControlRail(base({ keyboardHeight: 721 }));
    expect(fits).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 16, y: 67, width: 361, height: 56 },
    });
    const tucks = deriveControlRail(base({ keyboardHeight: 722 }));
    expect(tucks).toEqual({ kind: "tuck", rect: { x: 337, y: 70, width: 48, height: 48 } });
    if (tucks.kind !== "tuck") return;
    // The tuck still sits above the keyboard at this height.
    expect(tucks.rect.y + tucks.rect.height).toBeLessThanOrEqual(852 - 722);
  });

  test("R13 trackpad deck partial overlap: the column starts under the deck, not over it", () => {
    const input: MirrorControlRailInput = {
      ...duoBookLandscape,
      inputDeck: { x: 700, y: 300, width: 60, height: 200 },
    };
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 690, y: 508, width: 148, height: 288.375 },
    });
    if (rail.kind !== "rail") return;
    const deck = input.inputDeck;
    if (deck == null) return;
    expect(rail.rect.y).toBe(300 + 200 + 8);
    expect(overlap(rail.rect, deck)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
  });

  test("R14 tuck target: the handle is the 48dp minimum in both axes", () => {
    for (const input of [duoTabletop, iPadLandscape, base({ zoom: 2 })]) {
      const rail = deriveControlRail(input);
      expect(rail.kind).toBe("tuck");
      if (rail.kind !== "tuck") continue;
      expect(rail.rect.width).toBe(48);
      expect(rail.rect.height).toBe(48);
      expectInSafeArea(rail.rect, input);
    }
  });

  test("R15 column-height split: the column's own measured height gates the slot", () => {
    const wide = deriveControlRail({
      ...duoBookLandscape,
      capsule: { height: 44, width: 400, columnHeight: 880 },
    });
    // 788.375pt of column cannot host an 880pt stack plus the 8pt edge.
    expect(wide).toEqual({ kind: "tuck", rect: { x: 1294, y: 840, width: 48, height: 48 } });

    const fits = deriveControlRail({
      ...duoBookLandscape,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    });
    // The row height (44) alone would also pass; the 200pt column decides.
    expect(fits).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 690, y: 8, width: 148, height: 788.375 },
    });
  });
});

describe("fold/duo/ipad posture parity", () => {
  /**
   * One consistent panel: every posture draws the same capsule chips
   * (Display, optional Spaces/Keyboard/InputMode/Zoom, Disconnect) and the
   * same Display-card sections — the stage gates those on session
   * offers/capabilities, never on posture. Only the slot changes, and only
   * for measured reasons (crease geometry, letterbox bands, keyboard).
   *
   * Each case derives the layout AND the rail from one shared hinge/window
   * vector, exactly as MirrorStage does, then states the agreed slot and the
   * invariants. Cases with an exact literal already covered above (R1/R2/R4
   * duplicates) assert the agreement and the invariants instead of repeating
   * the rect.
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
    splitAtFold: input.splitAtFold,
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

  test("F3 Fold tabletop: laptop deck owns the controls, the rail tucks", () => {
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
    expect(rail).toEqual({ kind: "tuck", rect: { x: 1756, y: 2116, width: 48, height: 48 } });
    const hinge = input.hinge;
    if (rail.kind !== "tuck" || hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("F4 Fold book portrait: full picture, row and card on opposite sides of the crease", () => {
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
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 1181.5, y: 2108, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // The row stays wholly on one side of the crease; the card bounds stay on
    // the other. The halves are equal here, so either tie-break keeps the
    // opposite-sides pattern the asymmetric book cases use.
    expect(rail.rect.x).toBeGreaterThanOrEqual(hinge.rect.x + hinge.rect.width + 8);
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

  test("F5 Fold book landscape: right column, card on the other side", () => {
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
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1102, y: 8, width: 148, height: 1461.2 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // The column starts one 8pt gap right of the crease and stops 8pt above
    // the Dock zone.
    expect(rail.rect.x).toBe(hinge.rect.x + hinge.rect.width + 8);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
    const slot = derivePopoverSlot({
      window: { ...input.window },
      safeArea: { ...input.safeArea },
      rail: rail.rect,
      bounds: layout.popoverBounds,
    });
    // Above has no room (the column starts at the safe top), so the card
    // opens below the column's foot, clamped to the layout's own side.
    expect(slot).toMatchObject({ kind: "card", placement: "below" });
    if (slot?.kind === "card") {
      expect(overlap(slot.rect, rail.rect)).toBe(false);
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(
        hinge.rect.x - 8 + 0.001,
      );
    }
  });

  test("D1 Duo book, bent signal and null crease agree: one right column", () => {
    // Android reports the crease bent; iOS reports the same division with no
    // angle yet. The column is pure geometry (vertical crease + landscape +
    // real width), so both signals land on the R1 rect.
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
      expect(rail).toEqual({
        kind: "rail",
        slot: "right",
        column: true,
        rect: { x: 690, y: 8, width: 148, height: 788.375 },
      });
    }
  });

  test("D2 Duo tabletop, toggle on: same tuck as a bent hinge (R2 literal)", () => {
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
    expect(rail).toEqual({ kind: "tuck", rect: { x: 1294, y: 840, width: 48, height: 48 } });
  });

  test("D3 Duo tabletop, toggle off: flat, bottom rail — the rail follows the toggle", () => {
    // Regression: the rail used to read a null crease as laptop even with the
    // split off, tucking the controls while the layout drew no deck. The
    // bottom band here fits a row, so flat must draw it.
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
    // And the toggle back on restores the laptop tuck on the same geometry.
    const on = deriveMirrorLayout({ ...input, splitAtFold: true });
    expect(on.posture).toBe("laptop");
    expect(
      deriveControlRail(railFromLayout(on, { ...input, splitAtFold: true }, { height: 56, width: 361 }))
        .kind,
    ).toBe("tuck");
  });

  test("I1/iPad agreement: portrait draws the bottom row, landscape tucks for measured bands", () => {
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
    // No hinge, no deck: the tuck is the letterbox bands measuring too short
    // for a row (R6), the same rule that tucks a filled phone viewport.
    expect(landscapeRail.kind).toBe("tuck");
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

  /** Every case restates the invariants the matrix asks for. */
  const expectClear = (input: MirrorControlRailInput) => {
    const rail = deriveControlRail(input);
    expect(rail.rect.x).toBeGreaterThanOrEqual(input.safeArea.left);
    expect(rail.rect.y).toBeGreaterThanOrEqual(input.safeArea.top);
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(
      input.window.width - input.safeArea.right + 0.001,
    );
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(keyboardTop(input) + 0.001);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    if (input.hinge !== null) expect(overlap(rail.rect, input.hinge.rect)).toBe(false);
    return rail;
  };

  test("A3-1 book landscape with the keyboard up: the column stops above it", () => {
    const input = { ...duoBookLandscape, keyboardHeight: 300 };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 690, y: 8, width: 148, height: 584 },
    });
    expectClear(input);
  });

  test("A3-2 book portrait, keyboard and an accessibility capsule: the row stays on its side", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: true, rect: { x: 150, y: 0, width: 8, height: 852 } },
      keyboardHeight: 400,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 8, y: 67, width: 134, height: 168 },
    });
    const rail = expectClear(input);
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(150);
  });

  test("A3-3 tabletop with a keyboard short of the hinge: the 48dp handle stays above it", () => {
    const input = { ...duoTabletop, keyboardHeight: 200 };
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 1294, y: 640, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-4 phone portrait, keyboard and an accessibility capsule", () => {
    const input = base({
      keyboardHeight: 336,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 52.5, y: 67, width: 288, height: 168 },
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
      rect: { x: 690, y: 8, width: 148, height: 684 },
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
