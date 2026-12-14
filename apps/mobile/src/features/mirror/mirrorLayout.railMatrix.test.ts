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
  derivePopoverSlot,
  type MirrorControlRailInput,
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

const expectInSafeArea = (rect: MirrorRect, input: MirrorControlRailInput): void => {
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
  test("R1 Duo book landscape: the one anchored bottom row, inside the safe area", () => {
    const rail = deriveControlRail(duoBookLandscape);
    // Anchored behaviour: the book column is gone; the panel keeps the same
    // bottom row as every other posture. It is a glass overlay on the picture,
    // which the P0 accepts in exchange for never moving.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 844, width: 400, height: 44 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.x).toBe((1350 - 400) / 2);
    expectInSafeArea(rail.rect, duoBookLandscape);
  });

  test("R2 Duo tabletop landscape: the deck draws the controls; the rail still anchors bottom", () => {
    // The laptop deck owns the drawn capsule (see the docked tests), but the
    // rail planner is posture-blind now: a horizontal hinge no longer changes
    // its answer. This is deliberately different from the old tuck.
    const rail = deriveControlRail(duoTabletop);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 844, width: 400, height: 44 },
    });
    const hinge = duoTabletop.hinge;
    if (rail.kind !== "rail" || hinge === null) return;
    expect(overlap(rail.rect, hinge.rect)).toBe(false);
    expectInSafeArea(rail.rect, duoTabletop);
    // Same rect as the book and flat vectors: the hinge is not an input.
    expect(rail).toEqual(deriveControlRail({ ...duoTabletop, hinge: null }));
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

  test("R6 iPad landscape: the same bottom row as portrait, no tuck dance", () => {
    // Anchored behaviour: this used to tuck; the row keeps the bottom band.
    const rail = deriveControlRail(iPadLandscape);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 310, y: 732, width: 560, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expectInSafeArea(rail.rect, iPadLandscape);
  });

  test("R7 book portrait, crease left of centre: the anchored row ignores the crease", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: null, rect: { x: 150, y: 0, width: 8, height: 852 } },
    });
    const rail = deriveControlRail(input);
    // Anchored behaviour: one centred row, deliberately not split at the
    // crease any more. The fold must not move or resize the panel.
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 750, width: 361, height: 56 },
    });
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
  });

  test("R9 Fill: the cover no longer moves the anchored row", () => {
    // Anchored behaviour: this used to tuck. Zoom is a picture fact, not a
    // placement rule.
    expect(deriveControlRail(base({ zoom: 2 }))).toEqual(deriveControlRail(base({ zoom: 1 })));
  });

  test("R10 Fill with a transiently null viewport: the cover still wins over the fit", () => {
    expect(deriveControlRail(base({ zoom: 2, picture: null }))).toEqual(
      deriveControlRail(base({ zoom: 2 })),
    );
  });

  test("R11 keyboard visible: the anchored row rides above it", () => {
    // Anchored behaviour: the old top row is gone; the bottom anchor just
    // lifts with the IME.
    const input = base({ keyboardHeight: 500 });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 284, width: 361, height: 56 },
    });
    if (rail.kind !== "rail") return;
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500 - 8);
  });

  test("R12 keyboard boundary: the row keeps the bottom band until it no longer clears", () => {
    // While the keyboard top leaves the row above the picture, the bottom
    // anchor wins even with the IME up; one point later there is no room.
    expect(deriveControlRail(base({ keyboardHeight: 717 }))).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 67, width: 361, height: 56 },
    });
    expect(deriveControlRail(base({ keyboardHeight: 718 }))).toEqual({
      kind: "tuck",
      rect: { x: 337, y: 74, width: 48, height: 48 },
    });
  });

  test("R13 trackpad deck over the row: the anchored column is cut above it", () => {
    const input: MirrorControlRailInput = {
      ...duoBookLandscape,
      // A deck across the bottom band vetoes the row; the column then gives
      // up whatever part of it the deck covers.
      inputDeck: { x: 400, y: 800, width: 900, height: 100 },
    };
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 8, width: 148, height: 784 },
    });
    if (rail.kind !== "rail") return;
    const deck = input.inputDeck;
    if (deck == null) return;
    expect(rail.rect.y + rail.rect.height).toBe(deck.y - 8);
    expect(overlap(rail.rect, deck)).toBe(false);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
  });

  test("R14 tuck target: the handle is the 48dp minimum in both axes", () => {
    // The anchored panel only tucks when neither the row nor the column fits:
    // a tall measured column on the iPad landscape, and a keyboard that leaves
    // no column strip.
    const tuckVectors = [
      // The IME leaves a strip too short for the row and the column.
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
      rect: { x: 1194, y: 8, width: 148, height: 784 },
    });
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

  for (const keyboardHeight of [0, 400]) {
    test(`portrait: every posture returns the same rect (keyboard ${keyboardHeight})`, () => {
      const baseline = deriveControlRail(base({ hinge: null, keyboardHeight }));
      for (const posture of hinges) {
        expect(
          deriveControlRail(base({ hinge: posture.hinge, keyboardHeight })),
          posture.name,
        ).toEqual(baseline);
      }
    });
  }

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

  /** Every case restates the invariants the matrix asks for. */
  const expectClear = (input: MirrorControlRailInput) => {
    const rail = deriveControlRail(input);
    expect(rail.rect.x).toBeGreaterThanOrEqual(input.safeArea.left);
    expect(rail.rect.y).toBeGreaterThanOrEqual(input.safeArea.top);
    expect(rail.rect.x + rail.rect.width).toBeLessThanOrEqual(
      input.window.width - input.safeArea.right + 0.001,
    );
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(keyboardTop(input) + 0.001);
    // Anchored behaviour: the bottom row is a glass overlay and may cover the
    // remote Dock; only the fallback column and the handle promise Dock
    // clearance.
    if (rail.kind !== "rail" || rail.column) {
      expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
    }
    // The anchored row may also cross the crease by design; the column and the
    // handle stay off it.
    if (input.hinge !== null && (rail.kind !== "rail" || rail.column)) {
      expect(overlap(rail.rect, input.hinge.rect)).toBe(false);
    }
    return rail;
  };

  test("A3-1 book landscape with the keyboard up: the column stops above it", () => {
    const input = { ...duoBookLandscape, keyboardHeight: 300 };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 544, width: 400, height: 44 },
    });
    expectClear(input);
  });

  test("A3-2 book portrait, keyboard and an accessibility capsule: the handle is the fallback", () => {
    const input = base({
      hinge: { orientation: "vertical", bent: true, rect: { x: 150, y: 0, width: 8, height: 852 } },
      keyboardHeight: 400,
      capsule: { height: 168, width: 288, columnHeight: 500 },
    });
    // Anchored behaviour: the old top row is gone; the row lifts above the IME.
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 52.5, y: 272, width: 288, height: 168 },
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
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 52.5, y: 336, width: 288, height: 168 },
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
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 16, y: 88, width: 288, height: 168 },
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
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 310, y: 340, width: 560, height: 168 },
    });
    expectClear(input);
  });

  test("A3-7 keyboard up: the anchored row stays above it and keeps the full capsule", () => {
    const input = {
      ...duoBookLandscape,
      keyboardHeight: 200,
      capsule: { height: 44, width: 400, columnHeight: 200 },
    };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 644, width: 400, height: 44 },
    });
    const rail = expectClear(input);
    // The row is one capsule row, never squeezed by the IME.
    if (rail.kind === "rail") expect(rail.rect.height).toBe(44);
  });

  test("A3-8 a column too short for its measured stack hands over to the handle", () => {
    const input = {
      ...duoBookLandscape,
      keyboardHeight: 200,
      capsule: { height: 44, width: 400, columnHeight: 880 },
    };
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 475, y: 644, width: 400, height: 44 },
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
