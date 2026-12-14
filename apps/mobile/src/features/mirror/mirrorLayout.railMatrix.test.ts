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
  deriveRailContent,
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
 * The docked invariants every vector restates: inside the safe area, above the
 * keyboard, off the trackpad deck, and the same rect for every bend state of
 * the same crease. A right rail also keeps the far screen from the picture and
 * stays off the hinge, the Dock and the status pill band.
 */
const expectAnchored = (input: MirrorControlRailInput): ReturnType<typeof deriveControlRail> => {
  const rail = deriveControlRail(input);
  expectInSafeArea(rail.rect, input);
  expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(
    input.window.height - input.keyboardHeight + 0.001,
  );
  if (input.inputDeck != null) expect(overlap(rail.rect, input.inputDeck)).toBe(false);
  // Every slot now promises Dock clearance, primary rows included.
  expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
  if (rail.kind === "rail" && rail.column) {
    const hinge = input.hinge;
    if (hinge !== null) {
      expect(hinge.orientation).toBe("vertical");
      // The rail is in the right screen, past the crease, under the 32 pt pill.
      expect(rail.rect.x).toBeGreaterThanOrEqual(hinge.rect.x + hinge.rect.width);
      expect(overlap(rail.rect, hinge.rect)).toBe(false);
      expect(rail.rect.y).toBeGreaterThanOrEqual(input.safeArea.top + 32);
    }
  }
  // The bend never moves the panel: a fold state is not a placement input.
  if (input.hinge !== null) {
    expect(
      deriveControlRail({ ...input, hinge: { ...input.hinge, bent: !input.hinge.bent } }),
    ).toEqual(rail);
  }
  return rail;
};

/**
 * The picture slot the stage reserves around a docked rail: the picture (and
 * its Dock) fitted inside it must never meet the rail. If the rail were drawn
 * over the picture, this intersection would be non-empty.
 */
const expectContentClear = (
  input: MirrorControlRailInput,
  rail: ReturnType<typeof deriveControlRail>,
  creaseX?: number | null,
) => {
  if (rail.kind !== "rail") return null;
  const content = deriveRailContent(input.pane, rail, creaseX);
  expect(overlap(rail.rect, content)).toBe(false);
  expect(overlap(rail.rect, fitted(content))).toBe(false);
  expect(overlap(rail.rect, dock(fitted(content)))).toBe(false);
  return content;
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
  // The iPad's home indicator owns the bottom; the rail takes the top.
  horizontalEdge: "top",
});

describe("control rail matrix", () => {
  test("R1 Duo book landscape: the right-screen rail under the status pill", () => {
    const rail = deriveControlRail(duoBookLandscape);
    // The Duo geometry: 148 pt column at the right safe edge, one 32 pt pill
    // row plus an 8 pt gap below the top safe edge, sized by its chip stack.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 44 },
    });
    if (rail.kind !== "rail") return;
    // The crease is 674..682: the column is wholly on the right screen.
    expect(rail.rect.x).toBeGreaterThanOrEqual(682);
    expect(overlap(rail.rect, dock(fitted(duoBookLandscape.pane)))).toBe(false);
    expectInSafeArea(rail.rect, duoBookLandscape);
    expectAnchored(duoBookLandscape);
  });

  test("R2 Duo tabletop landscape: the deck draws the capsule, the rail stays on its edge", () => {
    // The laptop deck owns the drawn capsule (see the docked tests). The rail
    // planner still returns the one horizontal rail, below the hinge.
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

  test("R5 iPad portrait: the horizontal rail sits on the top edge", () => {
    const input = base({
      window: { width: 820, height: 1180 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 24, width: 820, height: 1136 },
      capsule: { height: 56, width: 560 },
      horizontalEdge: "top",
    });
    const rail = deriveControlRail(input);
    // The home indicator owns the bottom on iPad, so the rail takes the top.
    expect(rail).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 130, y: 32, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y).toBe(input.safeArea.top + 8);
    expectInSafeArea(rail.rect, input);
  });

  test("R6 iPad landscape: the same top rail as portrait", () => {
    const rail = deriveControlRail(iPadLandscape);
    expect(rail).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 310, y: 32, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y).toBe(iPadLandscape.safeArea.top + 8);
    expectInSafeArea(rail.rect, iPadLandscape);
  });

  test("R7 book portrait, crease left of centre: the rail takes the right screen", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 150, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    // y = 59 safe top + 32 pill + 8 gap; the 148 pt column hugs the right edge.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 237, y: 99, width: 148, height: 56 },
    });
    expectAnchored(input);
  });

  test("R8 book portrait, crease right of centre: the column narrows to its screen", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 250, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    // Right of the crease only 135 pt remain: 119 = 135 - both 8 pt edges.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 266, y: 99, width: 119, height: 56 },
    });
    if (rail.kind !== "rail" || input.hinge === null) return;
    expect(rail.rect.x).toBeGreaterThanOrEqual(input.hinge.rect.x + input.hinge.rect.width);
    expectAnchored(input);
  });

  test("R9 Fill: the Dock vetoes the row, so the fixed column takes over", () => {
    // At full cover the Dock zone moves under the bottom band with the
    // picture, so the fixed right column takes over instead of drawing over
    // the Dock; at fit the bottom row stands.
    expect(deriveControlRail(base({ zoom: 1 }))).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 750, width: 361, height: 56 },
    });
    expect(deriveControlRail(base({ zoom: 2 }))).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 237, y: 67, width: 148, height: 64 },
    });
  });

  test("R10 Fill with a transiently null viewport: the same rail", () => {
    expect(deriveControlRail(base({ zoom: 2, picture: null }))).toEqual(
      deriveControlRail(base({ zoom: 2 })),
    );
  });

  test("R11 keyboard visible: the rail rides above the IME", () => {
    const input = base({ keyboardHeight: 500 });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 284, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500);
    expectAnchored(input);
  });

  test("R12 keyboard boundary: the row fits at 725 and the handle takes 726", () => {
    expect(deriveControlRail(base({ keyboardHeight: 725 }))).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 59, width: 361, height: 56 },
    });
    expect(deriveControlRail(base({ keyboardHeight: 726 }))).toEqual({
      kind: "tuck",
      rect: { x: 337, y: 67, width: 48, height: 48 },
    });
  });

  test("R13 trackpad deck over the right rail: the column starts under it", () => {
    const input: MirrorControlRailInput = {
      ...duoBookLandscape,
      inputDeck: { x: 1100, y: 0, width: 250, height: 60 },
    };
    const rail = deriveControlRail(input);
    // The rail keeps its width and right edge; the deck pushes its top to 68.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 68, width: 148, height: 44 },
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
    // The rail tucks only when neither the row nor the column fits: an IME
    // that leaves no strip, and a tiny window.
    const tuckVectors = [
      base({ keyboardHeight: 726 }),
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

  test("R15 column-height split: the measured stack gates the right rail", () => {
    const deck = { x: 400, y: 800, width: 900, height: 100 };
    const wide = deriveControlRail({
      ...duoBookLandscape,
      inputDeck: deck,
      capsule: { height: 44, width: 400, columnHeight: 880 },
    });
    // 852pt of rail cannot host an 880pt stack; the handle keeps off the deck.
    expect(wide).toEqual({ kind: "tuck", rect: { x: 1294, y: 744, width: 48, height: 48 } });

    const fits = deriveControlRail({
      ...duoBookLandscape,
      inputDeck: deck,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    });
    expect(fits).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 200 },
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
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 726, y: 2108, width: 360, height: 56 },
    });
    const hinge = input.hinge;
    if (rail.kind !== "tuck" || hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(layout.pictureRect)))).toBe(false);
    expectInSafeArea(rail.rect, input);
  });

  test("F4 Fold book portrait: the Duo column clears picture, Dock and crease", () => {
    const input = layoutInput({
      window: { width: 1812, height: 2176 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: 900, y: 0, width: 12, height: 2176 },
      },
    });
    const layout = deriveMirrorLayout(input);
    expect(layout.posture).toBe("book");
    expect(layout.deckRect).toBeNull();
    expect(layout.capsule.mode).toBe("floating");
    const rail = deriveControlRail(railFromLayout(layout, input, { height: 56, width: 361 }));
    // Anchored doctrine with the overlap gates: the vertical crease puts the
    // right-screen column under the status pill, clear of the fitted picture
    // and the Dock.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1656, y: 40, width: 148, height: 56 },
    });
    if (rail.kind !== "rail") return;
    const hinge = input.hinge;
    if (hinge === null) return;
    // The column stands on the right screen, past the crease and under the
    // status pill; the card keeps the layout's own side.
    expect(rail.rect.x).toBeGreaterThanOrEqual(hinge.rect.x + hinge.rect.width);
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
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(hinge.rect.x - 8 + 0.001);
    }
  });

  test("F5 Fold book landscape: the anchored right column, card placed around it", () => {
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
    // Anchored doctrine: the vertical crease puts the right-screen column
    // under the status pill (same as D1). It clears the fitted picture and
    // the Dock by construction here.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 2020, y: 40, width: 148, height: 56 },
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
    // The right-side column leaves room below it, so the card opens below
    // the column's foot, clamped to the layout's own side of the crease.
    expect(slot).toMatchObject({ kind: "card", placement: "below" });
    if (slot?.kind === "card") {
      expect(overlap(slot.rect, rail.rect)).toBe(false);
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(hinge.rect.x - 8 + 0.001);
    }
  });

  test("D1 Duo book, bent signal and null crease agree: one right-edge column", () => {
    // Android reports the crease bent; iOS reports the same division with no
    // angle yet. Anchored doctrine: both land on the same right-screen column
    // under the status pill — the crease never picks the bottom row.
    for (const bent of [true, null] as const) {
      const input = layoutInput({
        window: { width: 1350, height: 900 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
        hinge: { orientation: "vertical", bent, rect: { x: 674, y: 0, width: 8, height: 900 } },
      });
      const layout = deriveMirrorLayout(input);
      const rail = deriveControlRail(railFromLayout(layout, input, { height: 44, width: 400 }));
      // Same anchored column as the R1 vector on this geometry.
      expect(rail).toEqual({
        kind: "rail",
        slot: "right",
        column: true,
        rect: { x: 1194, y: 40, width: 148, height: 44 },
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
      deriveControlRail(
        railFromLayout(on, { ...input, splitAtFold: true }, { height: 56, width: 361 }),
      ),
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
 * The docked rail: the fold's bend must never pick a different place or
 * shape. A vertical crease selects the right-screen column; a horizontal one
 * leaves the horizontal rail exactly where a flat window puts it. The grant
 * never reaches the planner at all.
 */
describe("anchored control panel", () => {
  const duo = (window: { width: number; height: number }, hingeX: number): MirrorControlRailInput =>
    base({
      window,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: hingeX, y: 0, width: 8, height: window.height },
      },
      pane: { x: 0, y: 32, width: window.width, height: window.height - 52 },
      capsule: { height: 56, width: 361, columnHeight: 56 },
    });

  test("a vertical crease anchors the right rail in every bent state", () => {
    const portrait = duo({ width: 900, height: 1350 }, 446);
    const settled = deriveControlRail(portrait);
    expect(settled).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 744, y: 72, width: 148, height: 56 },
    });
    if (portrait.hinge === null) return;
    for (const bent of [null, false]) {
      expect(
        deriveControlRail({ ...portrait, hinge: { ...portrait.hinge, bent } }),
        `bent ${bent}`,
      ).toEqual(settled);
    }
  });

  test("Duo portrait and landscape share one anchor: same edge, pill row and size", () => {
    // The window's long side sets x; y, width and height and the 8 pt right
    // inset are identical, which is the fixed position the person sees.
    const portrait = duo({ width: 900, height: 1350 }, 446);
    const landscape = duo({ width: 1350, height: 900 }, 671);
    expect(deriveControlRail(portrait)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 744, y: 72, width: 148, height: 56 },
    });
    expect(deriveControlRail(landscape)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 72, width: 148, height: 56 },
    });
    const a = deriveControlRail(portrait);
    const b = deriveControlRail(landscape);
    if (a.kind !== "rail" || b.kind !== "rail") return;
    // x follows the window's right edge; everything else is identical.
    expect(a.rect.y).toBe(b.rect.y);
    expect(a.rect.width).toBe(b.rect.width);
    expect(a.rect.height).toBe(b.rect.height);
    expect(a.rect.x + a.rect.width).toBe(900 - 8);
    expect(b.rect.x + b.rect.width).toBe(1350 - 8);
    // The picture keeps the far screen: 446 - 8 gap = 438 wide.
    expect(expectContentClear(portrait, a, 446)?.width).toBe(438);
    expect(expectContentClear(landscape, b, 671)?.width).toBe(671 - 8);
  });

  test("iPad: the top rail in portrait and landscape, unmoved by any crease", () => {
    const vector = (window: { width: number; height: number }): MirrorControlRailInput =>
      base({
        window,
        safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
        pane: { x: 0, y: 24, width: window.width, height: window.height - 44 },
        capsule: { height: 56, width: 560 },
        horizontalEdge: "top",
      });
    const portraitRail = deriveControlRail(vector({ width: 820, height: 1180 }));
    expect(portraitRail).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 130, y: 32, width: 560, height: 56 },
    });
    // The picture starts one gap below the rail, never under it.
    expect(expectContentClear(vector({ width: 820, height: 1180 }), portraitRail)?.y).toBe(
      32 + 56 + 8,
    );
    expect(
      expectContentClear(
        vector({ width: 1180, height: 820 }),
        deriveControlRail(vector({ width: 1180, height: 820 })),
      )?.y,
    ).toBe(32 + 56 + 8);
    expect(deriveControlRail(vector({ width: 1180, height: 820 }))).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 310, y: 32, width: 560, height: 56 },
    });
    // A horizontal crease is not a vertical one: the top rail stays put.
    const portrait = vector({ width: 820, height: 1180 });
    expect(
      deriveControlRail({
        ...portrait,
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 600, width: 820, height: 8 },
        },
      }),
    ).toEqual(deriveControlRail(portrait));
  });

  test("Galaxy: the bottom rail in portrait, the fixed column where the Dock owns the band", () => {
    const vector = (window: { width: number; height: number }): MirrorControlRailInput =>
      base({
        window,
        safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
        pane: { x: 0, y: 32, width: window.width, height: window.height - 52 },
        capsule: { height: 56, width: 361 },
        horizontalEdge: "bottom",
      });
    const portraitRail = deriveControlRail(vector({ width: 673, height: 841 }));
    expect(portraitRail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 156, y: 753, width: 361, height: 56 },
    });
    // The picture ends one gap above the rail, never under it.
    const content = expectContentClear(vector({ width: 673, height: 841 }), portraitRail);
    expect(content === null ? 0 : content.y + content.height).toBe(753 - 8);
    // In landscape the picture's Dock reaches the bottom row: the Dock
    // exclusion steps the rail to the right column instead of drawing over
    // it — and the picture still keeps the far side of the column.
    const landscape = vector({ width: 841, height: 673 });
    const landscapeRail = deriveControlRail(landscape);
    expect(landscapeRail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 685, y: 40, width: 148, height: 64 },
    });
    expect(expectContentClear(landscape, landscapeRail)?.width).toBe(685 - 8);
    // Tabletop keeps the deck in the stage; the planner's rail does not move.
    const portrait = vector({ width: 673, height: 841 });
    expect(
      deriveControlRail({
        ...portrait,
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 420, width: 673, height: 8 },
        },
      }),
    ).toEqual(deriveControlRail(portrait));
  });

  test("Galaxy book portrait shares the Duo right rail", () => {
    // The one measured geometry that moves a Galaxy off the bottom edge: a
    // vertical crease. Everything else about it is the Duo rule.
    const input = base({
      window: { width: 673, height: 841 },
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: true, rect: { x: 332, y: 0, width: 8, height: 841 } },
      pane: { x: 0, y: 32, width: 673, height: 789 },
      capsule: { height: 56, width: 361 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 517, y: 72, width: 148, height: 56 },
    });
    // The picture's slot ends one gap left of the crease: 332 - 8 = 324.
    expect(expectContentClear(input, rail, 332)?.width).toBe(324);
  });

  test("a horizontal crease leaves the bottom rail where a flat window puts it", () => {
    const input = base({
      window: { width: 673, height: 841 },
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 32, width: 673, height: 789 },
      capsule: { height: 56, width: 361 },
      horizontalEdge: "bottom",
    });
    const flat = deriveControlRail(input);
    expect(flat).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 156, y: 753, width: 361, height: 56 },
    });
    for (const bent of [true, null]) {
      const hinge = {
        orientation: "horizontal" as const,
        bent,
        rect: { x: 0, y: 420, width: 673, height: 8 },
      };
      expect(deriveControlRail({ ...input, hinge }), `bent ${bent}`).toEqual(flat);
    }
  });

  test("the horizontal rail hugs the requested edge with one width", () => {
    const shape = {
      window: { width: 820, height: 1180 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 24, width: 820, height: 1136 },
      capsule: { height: 56, width: 560 },
    };
    const top = deriveControlRail(base({ ...shape, horizontalEdge: "top" }));
    const bottom = deriveControlRail(base({ ...shape, horizontalEdge: "bottom" }));
    if (top.kind !== "rail" || bottom.kind !== "rail") return;
    expect(top.slot).toBe("top");
    expect(bottom.slot).toBe("bottom");
    expect(top.rect.x).toBe(bottom.rect.x);
    expect(top.rect.width).toBe(bottom.rect.width);
    expect(top.rect.height).toBe(bottom.rect.height);
    expect(top.rect.y).toBe(24 + 8);
    expect(bottom.rect.y + bottom.rect.height).toBe(1180 - 20 - 12);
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

  /** Every case restates the docked invariants the matrix asks for. */
  const expectClear = (input: MirrorControlRailInput) => {
    const rail = deriveControlRail(input);
    expect(rail.rect.x).toBeGreaterThanOrEqual(input.safeArea.left);
    expect(rail.rect.y).toBeGreaterThanOrEqual(input.safeArea.top);
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(
      input.window.width - input.safeArea.right + 0.001,
    );
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(keyboardTop(input) + 0.001);
    // Every slot promises Dock clearance; the crease is only checked for the
    // small column and the handle (the Duo row lives past it by construction).
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    if (input.hinge !== null && (rail.kind === "tuck" || (rail.kind === "rail" && rail.column))) {
      expect(overlap(rail.rect, input.hinge.rect)).toBe(false);
    }
    // The bend never moves or reshapes the panel.
    if (input.hinge !== null) {
      expect(
        deriveControlRail({ ...input, hinge: { ...input.hinge, bent: !input.hinge.bent } }),
      ).toEqual(rail);
    }
    return rail;
  };

  test("A3-1 book landscape with the keyboard up: the rail keeps the right screen", () => {
    const input = { ...duoBookLandscape, keyboardHeight: 300 };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 44 },
    });
    expectClear(input);
  });

  test("A3-2 book portrait, keyboard and an accessibility capsule: no chip fits, the handle draws", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: true, rect: { x: 150, y: 0, width: 8, height: 852 } },
      keyboardHeight: 400,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    // The right screen is 235 pt wide, but a 500 pt stack has no room above
    // the IME; the handle is the reachable fallback.
    expect(deriveControlRail(input)).toEqual({
      kind: "tuck",
      rect: { x: 337, y: 392, width: 48, height: 48 },
    });
    expectClear(input);
  });

  test("A3-3 tabletop with a keyboard short of the hinge: the rail stays below it", () => {
    const input = { ...duoTabletop, keyboardHeight: 200 };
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
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 52.5, y: 336, width: 288, height: 168 },
    });
    expectClear(input);
  });

  test("A3-5 small 320x568 area, keyboard and an accessibility capsule", () => {
    const input = base({
      window: { width: 320, height: 568 },
      safeArea: { top: 20, bottom: 0, left: 0, right: 0 },
      pane: { x: 0, y: 20, width: 320, height: 548 },
      keyboardHeight: 300,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 88, width: 288, height: 168 },
    });
    expectClear(input);
  });

  test("A3-6 iPad landscape, keyboard and an accessibility capsule: top rail", () => {
    const input = base({
      window: { width: 1180, height: 820 },
      safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
      pane: { x: 0, y: 24, width: 1180, height: 776 },
      keyboardHeight: 300,
      capsule: { height: 168, width: 560, columnHeight: 500 },
      horizontalEdge: "top",
    });
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "top",
      column: false,
      rect: { x: 310, y: 32, width: 560, height: 168 },
    });
    expectClear(input);
  });

  test("A3-7 keyboard shortens nothing of the right rail but keeps its stack", () => {
    const input = {
      ...duoBookLandscape,
      keyboardHeight: 200,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 200 },
    });
    const rail = expectClear(input);
    if (rail.kind === "rail") expect(rail.rect.height).toBeGreaterThanOrEqual(200);
  });

  test("A3-8 a right rail too short for its measured stack hands over to the handle", () => {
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
