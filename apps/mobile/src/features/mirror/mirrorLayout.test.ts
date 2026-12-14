/**
 * Vectors for `deriveMirrorLayout`: phone portrait and landscape, iPad full
 * and 1/3 split, Duo folded / flat / laptop (bent null, toggle on and off),
 * Galaxy folded / unfolded flat / tabletop / book, and keyboard up.
 *
 * Behaviour only: posture, which rects exist, crease clearance, capsule mode
 * and safe-area/ keyboard offsets. No source-text assertions.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveControlRail,
  deriveMirrorLayout,
  derivePopoverSlot,
  floatingCapsuleBottom,
  isDeckPanelReachable,
  type MirrorControlRailInput,
  type MirrorLayoutInput,
  type MirrorRect,
} from "./mirrorLayout.ts";

const phone: MirrorLayoutInput = {
  window: { width: 393, height: 852 },
  safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
  hinge: null,
  screenReader: false,
  keyboardHeight: 0,
  splitAtFold: true,
};

test("phone portrait is flat, picture inside the safe area", () => {
  const layout = deriveMirrorLayout(phone);
  expect(layout.posture).toBe("flat");
  expect(layout.deckRect).toBeNull();
  expect(layout.capsule.side).toBeNull();
  expect(layout.pictureRect).toEqual({ x: 0, y: 59, width: 393, height: 759 });
  expect(layout.capsule.mode).toBe("floating");
  expect(layout.capsule.bottom).toBe(46);
  expect(layout.capsule.labels).toBe(false);
});

test("phone landscape is flat with icon-only capsule", () => {
  const layout = deriveMirrorLayout({
    ...phone,
    window: { width: 852, height: 393 },
    safeArea: { top: 0, bottom: 21, left: 59, right: 59 },
  });
  expect(layout.posture).toBe("flat");
  expect(layout.pictureRect).toEqual({ x: 59, y: 0, width: 734, height: 372 });
  expect(layout.capsule.labels).toBe(true);
});

test("iPad full width is flat with labels", () => {
  const layout = deriveMirrorLayout({
    ...phone,
    window: { width: 1180, height: 820 },
    safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
  });
  expect(layout.posture).toBe("flat");
  expect(layout.capsule.labels).toBe(true);
  expect(layout.capsule.maxWidth).toBe(560);
});

test("iPad 1/3 split uses the icon-only capsule and clamps the popover", () => {
  const layout = deriveMirrorLayout({
    ...phone,
    window: { width: 375, height: 820 },
    safeArea: { top: 24, bottom: 20, left: 0, right: 0 },
  });
  expect(layout.posture).toBe("flat");
  expect(layout.capsule.labels).toBe(false);
  expect(layout.popoverBounds.width).toBeLessThanOrEqual(375);
});

describe("Duo (iOS division, bent null)", () => {
  const duoOpen: MirrorLayoutInput = {
    window: { width: 1350, height: 900 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal",
      bent: null,
      rect: { x: 0, y: 446, width: 1350, height: 8 },
    },
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
  };

  test("laptop split with the toggle on: picture above, deck below, docked capsule", () => {
    const layout = deriveMirrorLayout(duoOpen);
    expect(layout.posture).toBe("laptop");
    expect(layout.pictureRect).toEqual({ x: 0, y: 0, width: 1350, height: 438 });
    expect(layout.deckRect).toEqual({ x: 0, y: 462, width: 1350, height: 438 });
    expect(layout.capsule.mode).toBe("docked");
    expect(layout.popoverBounds).toEqual(layout.deckRect);
  });

  test("toggle off stays flat: nothing crosses the crease by splitting", () => {
    const layout = deriveMirrorLayout({ ...duoOpen, splitAtFold: false });
    expect(layout.posture).toBe("flat");
    expect(layout.deckRect).toBeNull();
    expect(layout.capsule.mode).toBe("floating");
  });

  test("folded Duo (no hinge) is flat", () => {
    const layout = deriveMirrorLayout({ ...duoOpen, hinge: null });
    expect(layout.posture).toBe("flat");
  });
});

describe("Galaxy fold", () => {
  const unfolded: MirrorLayoutInput = {
    window: { width: 1812, height: 2176 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: null,
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
  };

  test("folded Galaxy is flat", () => {
    const layout = deriveMirrorLayout({
      ...unfolded,
      window: { width: 904, height: 2176 },
    });
    expect(layout.posture).toBe("flat");
  });

  test("unfolded flat Galaxy is one full picture", () => {
    const layout = deriveMirrorLayout(unfolded);
    expect(layout.posture).toBe("flat");
    expect(layout.pictureRect).toEqual({ x: 0, y: 0, width: 1812, height: 2176 });
  });

  test("tabletop (horizontal, bent): picture above, deck below, 8pt clearance", () => {
    const layout = deriveMirrorLayout({
      ...unfolded,
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 1084, width: 1812, height: 8 },
      },
    });
    expect(layout.posture).toBe("laptop");
    expect(layout.pictureRect.y).toBe(0);
    expect(layout.pictureRect.height).toBe(1076);
    expect(layout.deckRect?.y).toBe(1100);
    // 8pt clearance on both sides of the 8pt hinge.
    expect((layout.deckRect?.y ?? 0) - (layout.pictureRect.height ?? 0)).toBe(24);
    expect(layout.capsule.mode).toBe("docked");
  });

  test("book (vertical, bent): full picture, capsule and popover on the wider side", () => {
    const layout = deriveMirrorLayout({
      ...unfolded,
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: 600, y: 0, width: 12, height: 2176 },
      },
    });
    expect(layout.posture).toBe("book");
    expect(layout.pictureRect).toEqual({ x: 0, y: 0, width: 1812, height: 2176 });
    expect(layout.deckRect).toBeNull();
    expect(layout.capsule.mode).toBe("floating");
    // Crease at 600..612 (+8 clearance): the right side is wider.
    expect(layout.popoverBounds).toEqual({ x: 620, y: 0, width: 1192, height: 2176 });
    expect(layout.capsule.side).toBe("right");
    expect(layout.capsule.maxWidth).toBe(560);
  });

  test("book side follows the hinge, not a landscape cutout", () => {
    const layout = deriveMirrorLayout({
      ...unfolded,
      window: { width: 1812, height: 2176 },
      // A left cutout wider than the 16pt M3 threshold must not flip the side.
      safeArea: { top: 0, bottom: 0, left: 48, right: 0 },
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: 600, y: 0, width: 12, height: 2176 },
      },
    });
    expect(layout.posture).toBe("book");
    expect(layout.capsule.side).toBe("right");
    expect(layout.popoverBounds.x).toBe(620);
  });

  test("unbent vertical crease stays flat (no book without a bent signal)", () => {
    const layout = deriveMirrorLayout({
      ...unfolded,
      hinge: {
        orientation: "vertical",
        bent: false,
        rect: { x: 900, y: 0, width: 12, height: 2176 },
      },
    });
    expect(layout.posture).toBe("flat");
  });
});

test("keyboard lifts the floating capsule and shrinks the docked deck", () => {
  const floating = deriveMirrorLayout({ ...phone, keyboardHeight: 336 });
  expect(floating.capsule.bottom).toBe(46 + 336);
  // The animated lift starts from the keyboard-free base: the container keeps
  // this bottom and translates by the keyboard height.
  expect(floatingCapsuleBottom(phone.safeArea.bottom)).toBe(46);
  expect(floating.capsule.bottom).toBe(floatingCapsuleBottom(phone.safeArea.bottom) + 336);
  // The picture itself does not move: zoom and fit are this device's drawing.
  expect(floating.pictureRect).toEqual(deriveMirrorLayout(phone).pictureRect);

  const laptop: MirrorLayoutInput = {
    ...phone,
    window: { width: 1350, height: 900 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal",
      bent: true,
      rect: { x: 0, y: 446, width: 1350, height: 8 },
    },
    keyboardHeight: 300,
  };
  const docked = deriveMirrorLayout(laptop);
  expect(docked.capsule.mode).toBe("docked");
  expect(docked.deckRect?.height).toBe(438 - 300);
});

describe("tabletop deck geometry (additive, laptop only)", () => {
  const duoOpen: MirrorLayoutInput = {
    window: { width: 1350, height: 900 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal",
      bent: null,
      rect: { x: 0, y: 446, width: 1350, height: 8 },
    },
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
  };
  const galaxyTabletop: MirrorLayoutInput = {
    window: { width: 1812, height: 2176 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal",
      bent: true,
      rect: { x: 0, y: 1084, width: 1812, height: 8 },
    },
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
  };
  const narrowTabletop: MirrorLayoutInput = {
    window: { width: 412, height: 914 },
    safeArea: { top: 36, bottom: 24, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal",
      bent: true,
      rect: { x: 0, y: 457, width: 412, height: 0 },
    },
    screenReader: false,
    keyboardHeight: 0,
    splitAtFold: true,
  };

  const fixtures: ReadonlyArray<{
    readonly name: string;
    readonly input: MirrorLayoutInput;
    readonly deckRect: { x: number; y: number; width: number; height: number };
    readonly state: "roomy" | "short" | "covered";
    readonly controlsRect: { x: number; y: number; width: number; height: number };
    readonly placement: "below" | "beside" | "above";
    readonly reachable: boolean;
    readonly panelRect: { x: number; y: number; width: number; height: number };
  }> = [
    {
      name: "Duo roomy: the panel starts under the capsule, no fold-row slot",
      input: duoOpen,
      deckRect: { x: 0, y: 462, width: 1350, height: 438 },
      state: "roomy",
      controlsRect: { x: 0, y: 462, width: 1350, height: 438 },
      placement: "below",
      reachable: true,
      panelRect: { x: 395, y: 542, width: 560, height: 346 },
    },
    {
      name: "Duo roomy with a wrapped capsule",
      input: { ...duoOpen, dockedCapsule: { height: 112, pad: 12 } },
      deckRect: { x: 0, y: 462, width: 1350, height: 438 },
      state: "roomy",
      controlsRect: { x: 0, y: 462, width: 1350, height: 438 },
      placement: "below",
      reachable: true,
      panelRect: { x: 395, y: 598, width: 560, height: 290 },
    },
    {
      name: "Duo roomy with the gesture deck over the panel's foot: cut at its top",
      input: { ...duoOpen, inputDeck: { x: 0, y: 700, width: 1350, height: 200 } },
      deckRect: { x: 0, y: 462, width: 1350, height: 438 },
      state: "roomy",
      controlsRect: { x: 0, y: 462, width: 1350, height: 438 },
      placement: "below",
      reachable: true,
      panelRect: { x: 395, y: 542, width: 560, height: 158 },
    },
    {
      name: "Duo roomy with the gesture deck over the panel head: refused",
      input: { ...duoOpen, inputDeck: { x: 0, y: 560, width: 1350, height: 340 } },
      deckRect: { x: 0, y: 462, width: 1350, height: 438 },
      state: "roomy",
      controlsRect: { x: 0, y: 462, width: 1350, height: 438 },
      placement: "below",
      reachable: false,
      panelRect: { x: 395, y: 542, width: 560, height: 0 },
    },
    {
      name: "Duo short and wide: the panel sits beside the capsule",
      input: { ...duoOpen, keyboardHeight: 260 },
      deckRect: { x: 0, y: 462, width: 1350, height: 178 },
      state: "short",
      controlsRect: { x: 0, y: 462, width: 1350, height: 178 },
      placement: "beside",
      reachable: true,
      panelRect: { x: 967, y: 474, width: 360, height: 154 },
    },
    {
      name: "Duo short, too low for beside: above the hinge",
      input: { ...duoOpen, keyboardHeight: 300 },
      deckRect: { x: 0, y: 462, width: 1350, height: 138 },
      state: "short",
      controlsRect: { x: 0, y: 462, width: 1350, height: 138 },
      placement: "above",
      reachable: true,
      panelRect: { x: 495, y: 66, width: 360, height: 360 },
    },
    {
      name: "Duo covered by the keyboard",
      input: { ...duoOpen, keyboardHeight: 400 },
      deckRect: { x: 0, y: 462, width: 1350, height: 38 },
      state: "covered",
      controlsRect: { x: 0, y: 358, width: 1350, height: 80 },
      placement: "above",
      reachable: true,
      panelRect: { x: 495, y: 0, width: 360, height: 346 },
    },
    {
      name: "Galaxy tabletop",
      input: galaxyTabletop,
      deckRect: { x: 0, y: 1100, width: 1812, height: 1076 },
      state: "roomy",
      controlsRect: { x: 0, y: 1100, width: 1812, height: 1076 },
      placement: "below",
      reachable: true,
      panelRect: { x: 626, y: 1180, width: 560, height: 984 },
    },
    {
      name: "Narrow tabletop",
      input: narrowTabletop,
      deckRect: { x: 0, y: 465, width: 412, height: 425 },
      state: "roomy",
      controlsRect: { x: 0, y: 465, width: 412, height: 425 },
      placement: "below",
      reachable: true,
      panelRect: { x: 16, y: 545, width: 380, height: 333 },
    },
    {
      name: "Narrow tabletop, keyboard top at 354: controls stay above it",
      input: { ...narrowTabletop, keyboardHeight: 560 },
      deckRect: { x: 0, y: 465, width: 412, height: 0 },
      state: "covered",
      controlsRect: { x: 0, y: 274, width: 412, height: 80 },
      placement: "above",
      reachable: true,
      panelRect: { x: 26, y: 36, width: 360, height: 226 },
    },
    {
      name: "Narrow tabletop, keyboard over the deck",
      input: { ...narrowTabletop, keyboardHeight: 400 },
      deckRect: { x: 0, y: 465, width: 412, height: 49 },
      state: "covered",
      controlsRect: { x: 0, y: 369, width: 412, height: 80 },
      placement: "above",
      reachable: true,
      panelRect: { x: 26, y: 36, width: 360, height: 321 },
    },
    {
      name: "Narrow tabletop, keyboard leaves a short deck",
      input: { ...narrowTabletop, keyboardHeight: 336 },
      deckRect: { x: 0, y: 465, width: 412, height: 113 },
      state: "short",
      controlsRect: { x: 0, y: 465, width: 412, height: 113 },
      placement: "above",
      reachable: true,
      panelRect: { x: 26, y: 77, width: 360, height: 360 },
    },
    {
      name: "Short pane: the measured capsule exceeds the region, picker refused",
      input: {
        ...duoOpen,
        safeArea: { top: 36, bottom: 0, left: 0, right: 0 },
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 190, width: 1350, height: 8 },
        },
        keyboardHeight: 600,
        dockedCapsule: { height: 160, pad: 12 },
      },
      deckRect: { x: 0, y: 206, width: 1350, height: 94 },
      state: "covered",
      controlsRect: { x: 0, y: 36, width: 1350, height: 146 },
      placement: "above",
      reachable: false,
      panelRect: { x: 495, y: 36, width: 360, height: 0 },
    },
    {
      name: "Short pane with a head: bounded scroll card",
      input: {
        ...duoOpen,
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 300, width: 1350, height: 8 },
        },
        keyboardHeight: 600,
        dockedCapsule: { height: 160, pad: 12 },
      },
      deckRect: { x: 0, y: 316, width: 1350, height: 0 },
      state: "covered",
      controlsRect: { x: 0, y: 108, width: 1350, height: 184 },
      placement: "above",
      reachable: true,
      panelRect: { x: 495, y: 0, width: 360, height: 96 },
    },
  ];

  const overlaps = (
    a: { x: number; y: number; width: number; height: number },
    b: { x: number; y: number; width: number; height: number },
  ) =>
    a.width > 0 &&
    a.height > 0 &&
    b.width > 0 &&
    b.height > 0 &&
    a.x < b.x + b.width &&
    b.x < a.x + a.width &&
    a.y < b.y + b.height &&
    b.y < a.y + a.height;

  test("T1-T9: the picture never moves; controls and panel stay in the visible region", () => {
    for (const fixture of fixtures) {
      const layout = deriveMirrorLayout(fixture.input);
      const hinge = fixture.input.hinge;
      expect(hinge).not.toBeNull();
      if (hinge === null || layout.deck === null) {
        expect(layout.deck).not.toBeNull();
        continue;
      }
      const hingeTop = hinge.rect.y - 8;
      const keyboardTop = fixture.input.window.height - fixture.input.keyboardHeight;
      const visibleBottom = Math.min(hingeTop, keyboardTop);
      const label = fixture.name;

      // Existing fields keep their value: only the deck is new.
      expect(layout.deckRect, label).toEqual(fixture.deckRect);
      expect(layout.popoverBounds, label).toEqual(fixture.deckRect);
      expect(layout.capsule.mode, label).toBe("docked");
      expect(layout.pictureRect.height, label).toBe(hingeTop - fixture.input.safeArea.top);
      expect(layout.deck.state, label).toBe(fixture.state);
      expect(layout.deck.controlsRect, label).toEqual(fixture.controlsRect);
      expect(layout.deck.panel.placement, label).toBe(fixture.placement);
      expect(layout.deck.panel.reachable, label).toBe(fixture.reachable);
      expect(layout.deck.panel.rect, label).toEqual(fixture.panelRect);

      // The Split row is not rendered: no field and no reserved slot.
      expect(Object.keys(layout.deck).sort(), label).toEqual(["controlsRect", "panel", "state"]);

      // Hinge clearance: nothing in the deck touches the hinge band.
      for (const rect of [layout.deck.controlsRect, layout.deck.panel.rect]) {
        expect(
          overlaps(rect, {
            x: hinge.rect.x,
            y: hingeTop,
            width: hinge.rect.width,
            height: hinge.rect.height + 16,
          }),
          label,
        ).toBe(false);
      }

      // Covered controls clamp to the visible region, keyboard included.
      if (layout.deck.state === "covered") {
        expect(layout.deck.controlsRect.y, label).toBeGreaterThanOrEqual(
          fixture.input.safeArea.top,
        );
        expect(
          layout.deck.controlsRect.y + layout.deck.controlsRect.height,
          label,
        ).toBeLessThanOrEqual(visibleBottom + 0.001);
        // The nominal capsule fits above the keyboard whenever the band does.
        if (
          layout.deck.controlsRect.height >=
          (fixture.input.dockedCapsule?.pad ?? 12) +
            (fixture.input.dockedCapsule?.height ?? 56) +
            12
        ) {
          expect(
            layout.deck.controlsRect.y +
              (fixture.input.dockedCapsule?.pad ?? 12) +
              (fixture.input.dockedCapsule?.height ?? 56),
            label,
          ).toBeLessThanOrEqual(keyboardTop);
        }
        // An unreachable card is never opened at zero height.
        if (!layout.deck.panel.reachable) {
          expect(layout.deck.panel.rect.height, label).toBe(0);
        }
      }

      // A below/beside panel stays inside the deck.
      if (layout.deck.panel.placement !== "above") {
        const panel = layout.deck.panel.rect;
        expect(panel.y, label).toBeGreaterThanOrEqual(layout.deckRect?.y ?? 0);
        expect(panel.y + panel.height, label).toBeLessThanOrEqual(
          (layout.deckRect?.y ?? 0) + (layout.deckRect?.height ?? 0),
        );
      }

      // Non-laptop postures keep deck null: toggle off on a null crease and
      // no hinge at all.
      if (hinge.bent === null) {
        expect(deriveMirrorLayout({ ...fixture.input, splitAtFold: false }).deck, label).toBeNull();
      }
      expect(deriveMirrorLayout({ ...fixture.input, hinge: null }).deck, label).toBeNull();
    }
  });

  test("degenerate panes stay finite, non-negative and off the hinge", () => {
    const degenerate: MirrorLayoutInput[] = [
      // Keyboard taller than the whole window.
      { ...duoOpen, keyboardHeight: 2000 },
      // Hinge above the safe area and a keyboard over the deck.
      {
        ...duoOpen,
        safeArea: { top: 80, bottom: 40, left: 0, right: 0 },
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 20, width: 1350, height: 8 },
        },
        keyboardHeight: 800,
      },
      // Window smaller than the capsule band.
      {
        window: { width: 80, height: 60 },
        safeArea: { top: 10, bottom: 10, left: 10, right: 10 },
        hinge: {
          orientation: "horizontal",
          bent: true,
          rect: { x: 0, y: 20, width: 80, height: 4 },
        },
        screenReader: false,
        keyboardHeight: 0,
        splitAtFold: true,
      },
      // A broken capsule report never produces a negative band.
      { ...duoOpen, dockedCapsule: { height: -10, pad: -5 } },
      { ...duoOpen, dockedCapsule: { height: Number.NaN, pad: Number.NaN } },
    ];
    for (const input of degenerate) {
      const layout = deriveMirrorLayout(input);
      const deck = layout.deck;
      expect(deck).not.toBeNull();
      if (deck === null) continue;
      const hinge = input.hinge;
      if (hinge === null) continue;
      const hingeTop = hinge.rect.y - 8;
      const rects = [deck.controlsRect, deck.panel.rect];
      for (const rect of rects) {
        for (const value of [rect.x, rect.y, rect.width, rect.height]) {
          expect(Number.isFinite(value)).toBe(true);
          expect(value).toBeGreaterThanOrEqual(0);
        }
        expect(
          overlaps(rect, {
            x: hinge.rect.x,
            y: hingeTop,
            width: hinge.rect.width,
            height: hinge.rect.height + 16,
          }),
        ).toBe(false);
      }
      const keyboardTop = input.window.height - input.keyboardHeight;
      if (deck.state === "covered") {
        expect(deck.controlsRect.y).toBeGreaterThanOrEqual(input.safeArea.top);
        if (keyboardTop >= input.safeArea.top && deck.controlsRect.height > 0) {
          expect(deck.controlsRect.y + deck.controlsRect.height).toBeLessThanOrEqual(
            Math.min(hingeTop, keyboardTop) + 0.001,
          );
        }
      }
      // An unreachable card never carries height.
      if (!deck.panel.reachable) expect(deck.panel.rect.height).toBe(0);
    }
  });

  test("K1-K7, S1-S4, P1: reachability needs a positive card area", () => {
    const duoLow: MirrorLayoutInput = {
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 300, width: 1350, height: 8 },
      },
      screenReader: false,
      keyboardHeight: 600,
      splitAtFold: true,
    };
    // A roomy deck whose column has no width: reachable but undrawable.
    const zeroWidth: MirrorLayoutInput = {
      window: { width: 400, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 184, right: 184 },
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 446, width: 400, height: 8 },
      },
      screenReader: false,
      keyboardHeight: 0,
      splitAtFold: true,
    };
    const fixtures: ReadonlyArray<{
      readonly name: string;
      readonly input: MirrorLayoutInput;
      readonly controlsRect: { x: number; y: number; width: number; height: number };
      readonly panelRect: { x: number; y: number; width: number; height: number };
      readonly layoutReachable: boolean;
      readonly reachable: boolean;
    }> = [
      {
        name: "K1 narrow covered, keyboard top 354",
        input: { ...narrowTabletop, keyboardHeight: 560 },
        controlsRect: { x: 0, y: 274, width: 412, height: 80 },
        panelRect: { x: 26, y: 36, width: 360, height: 226 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "K2 narrow covered, keyboard top 184: exactly the 56 head",
        input: { ...narrowTabletop, keyboardHeight: 730 },
        controlsRect: { x: 0, y: 104, width: 412, height: 80 },
        panelRect: { x: 26, y: 36, width: 360, height: 56 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "K3 narrow covered, keyboard top 183: one point short",
        input: { ...narrowTabletop, keyboardHeight: 731 },
        controlsRect: { x: 0, y: 103, width: 412, height: 80 },
        panelRect: { x: 26, y: 36, width: 360, height: 0 },
        layoutReachable: false,
        reachable: false,
      },
      {
        name: "K4 narrow covered, keyboard top 160",
        input: { ...narrowTabletop, keyboardHeight: 754 },
        controlsRect: { x: 0, y: 80, width: 412, height: 80 },
        panelRect: { x: 26, y: 36, width: 360, height: 0 },
        layoutReachable: false,
        reachable: false,
      },
      {
        name: "K5 narrow covered, keyboard taller than the window",
        input: { ...narrowTabletop, keyboardHeight: 2000 },
        controlsRect: { x: 0, y: 36, width: 412, height: 0 },
        panelRect: { x: 26, y: 36, width: 360, height: 0 },
        layoutReachable: false,
        reachable: false,
      },
      {
        name: "K6 narrow short",
        input: { ...narrowTabletop, keyboardHeight: 336 },
        controlsRect: { x: 0, y: 465, width: 412, height: 113 },
        panelRect: { x: 26, y: 77, width: 360, height: 360 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "K7 narrow roomy",
        input: narrowTabletop,
        controlsRect: { x: 0, y: 465, width: 412, height: 425 },
        panelRect: { x: 16, y: 545, width: 380, height: 333 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "S1 Duo low, capsule 160: bounded card",
        input: { ...duoLow, dockedCapsule: { height: 160, pad: 12 } },
        controlsRect: { x: 0, y: 108, width: 1350, height: 184 },
        panelRect: { x: 495, y: 0, width: 360, height: 96 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "S2 Duo low, capsule 200: exactly the 56 head",
        input: { ...duoLow, dockedCapsule: { height: 200, pad: 12 } },
        controlsRect: { x: 0, y: 68, width: 1350, height: 224 },
        panelRect: { x: 495, y: 0, width: 360, height: 56 },
        layoutReachable: true,
        reachable: true,
      },
      {
        name: "S3 Duo low, capsule 201: one point short",
        input: { ...duoLow, dockedCapsule: { height: 201, pad: 12 } },
        controlsRect: { x: 0, y: 67, width: 1350, height: 225 },
        panelRect: { x: 495, y: 0, width: 360, height: 0 },
        layoutReachable: false,
        reachable: false,
      },
      {
        name: "S4 roomy deck with a zero-width column",
        input: zeroWidth,
        controlsRect: { x: 184, y: 462, width: 32, height: 438 },
        panelRect: { x: 200, y: 542, width: 0, height: 346 },
        layoutReachable: true,
        reachable: false,
      },
    ];

    for (const fixture of fixtures) {
      const layout = deriveMirrorLayout(fixture.input);
      expect(layout.deck, fixture.name).not.toBeNull();
      if (layout.deck === null) continue;
      expect(layout.deck.controlsRect, fixture.name).toEqual(fixture.controlsRect);
      expect(layout.deck.panel.rect, fixture.name).toEqual(fixture.panelRect);
      expect(layout.deck.panel.reachable, fixture.name).toBe(fixture.layoutReachable);
      expect(isDeckPanelReachable(layout.deck), fixture.name).toBe(fixture.reachable);
    }

    // P1: no deck (flat, book, toggle off) keeps the floating path open.
    const noHinge = deriveMirrorLayout({
      ...narrowTabletop,
      hinge: null,
      keyboardHeight: 754,
    });
    expect(noHinge.deck).toBeNull();
    expect(isDeckPanelReachable(noHinge.deck)).toBe(true);
  });
});

describe("compact control rail", () => {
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
  const overlap = (a: MirrorRect, b: MirrorRect) =>
    a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
  const fitted = (pane: MirrorRect) => {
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
  const dock = (f: MirrorRect): MirrorRect => ({
    x: f.x + (f.width - f.width * 0.4) / 2,
    y: f.y + f.height - f.height * 0.08,
    width: f.width * 0.4,
    height: f.height * 0.08,
  });

  test("portrait keeps the bottom rail under the picture", () => {
    const rail = deriveControlRail(base());
    expect(rail.kind).toBe("rail");
    if (rail.kind !== "rail") return;
    expect(rail.slot).toBe("bottom");
    expect(overlap(rail.rect, fitted(base().pane))).toBe(false);
    expect(overlap(rail.rect, dock(fitted(base().pane)))).toBe(false);
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 34 - 8);
  });

  test("landscape letterbox too short: the Dock vetoes the row, the column holds", () => {
    const input = base({
      window: { width: 852, height: 393 },
      safeArea: { top: 0, bottom: 21, left: 59, right: 59 },
      pane: { x: 59, y: 0, width: 734, height: 372 },
      capsule: { height: 56, width: 560 },
    });
    const rail = deriveControlRail(input);
    // The bottom band sits on the Dock zone here, so the fixed right column
    // takes over instead of drawing over it. The docked rail reserves its
    // edge; the picture keeps the rest.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 637, y: 8, width: 148, height: 64 },
    });
    expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(393 - 21);
  });

  test("Duo landscape: the right rail under the status pill", () => {
    const input = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 44 },
    });
    // The 32 pt pill row plus the 8 pt gap sit between the safe top and the rail.
    expect(rail.rect.y).toBe(0 + 32 + 8);
    expect(rail.rect.x).toBeGreaterThanOrEqual(682);
    expect(overlap(rail.rect, dock(fitted(input.pane)))).toBe(false);
  });

  test("a hinge near the edge narrows the rail but keeps it on its screen", () => {
    const input = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "vertical",
        bent: null,
        rect: { x: 1200, y: 0, width: 8, height: 900 },
      },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400 },
    });
    const rail = deriveControlRail(input);
    // Right of the crease only 142 pt remain: 126 = 142 - both 8 pt edges.
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1216, y: 40, width: 126, height: 44 },
    });
    expect(rail.rect.x).toBeGreaterThanOrEqual(1208);
  });

  test("the keyboard never pushes the rail over it", () => {
    const input = base({ keyboardHeight: 500 });
    const rail = deriveControlRail(input);
    if (rail.kind === "rail")
      expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500 - 8);
    else expect(rail.rect.y + rail.rect.height).toBeLessThanOrEqual(852 - 500 - 8);
  });

  test("a laptop deck owns the drawn controls; the posture-blind panel still anchors", () => {
    const input = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 446, width: 1350, height: 8 },
      },
      pane: { x: 0, y: 0, width: 1350, height: 446 },
    });
    // Anchored behaviour: the hinge no longer changes the planner's answer;
    // in laptop posture the deck draws the capsule instead of this rail.
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "bottom",
      column: false,
      rect: { x: 494.5, y: 832, width: 361, height: 56 },
    });
  });

  test("the trackpad deck is never covered by the right column", () => {
    const input = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400 },
      inputDeck: { x: 1100, y: 700, width: 250, height: 200 },
    });
    const rail = deriveControlRail(input);
    expect(rail.kind).toBe("rail");
    if (rail.kind === "rail") expect(overlap(rail.rect, input.inputDeck!)).toBe(false);
  });

  test("a portrait book rail takes the right screen whatever side the crease is on", () => {
    const crease = (x: number) =>
      base({
        window: { width: 393, height: 852 },
        hinge: { orientation: "vertical", bent: null, rect: { x, y: 0, width: 8, height: 852 } },
        pane: { x: 0, y: 59, width: 393, height: 759 },
      });
    const left = deriveControlRail(crease(150));
    const right = deriveControlRail(crease(250));
    expect(left).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 237, y: 99, width: 148, height: 56 },
    });
    // The column narrows to the screen it keeps, never crossing the crease.
    expect(right).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 266, y: 99, width: 119, height: 56 },
    });
  });

  test("at Fill the Dock vetoes the row for the right column; at fit the bottom row stands", () => {
    // At full cover the Dock zone moves under the bottom band with the
    // picture, so the fixed right column takes over instead of drawing over
    // it; at fit the bottom row stands.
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

  test("a trackpad deck moves the fallback column under it", () => {
    const input = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400 },
      inputDeck: { x: 1100, y: 700, width: 250, height: 200 },
    });
    const rail = deriveControlRail(input);
    expect(rail).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 1194, y: 40, width: 148, height: 44 },
    });
    if (rail.kind === "rail") expect(overlap(rail.rect, input.inputDeck!)).toBe(false);
  });

  test("the column uses its own measured height, not the row's", () => {
    const wide = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400, columnHeight: 880 },
    });
    expect(deriveControlRail(wide).kind).toBe("tuck");
    const fits = base({
      window: { width: 1350, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
      pane: { x: 0, y: 0, width: 1350, height: 900 },
      capsule: { height: 44, width: 400, columnHeight: 200 },
    });
    expect(deriveControlRail(fits).kind).toBe("rail");
  });

  test("an accessibility-sized capsule yields to the fixed column over the Dock", () => {
    // A narrow pane whose rows are three wrapped chips tall. The bottom band
    // sits on the Dock zone here, so the fixed right column takes over.
    const input = base({
      window: { width: 320, height: 568 },
      safeArea: { top: 20, bottom: 0, left: 0, right: 0 },
      pane: { x: 0, y: 20, width: 320, height: 548 },
      capsule: { height: 168, width: 288 },
    });
    // The picture's Dock reaches the row, so the fixed column holds the
    // wrapped capsule instead.
    expect(deriveControlRail(input)).toEqual({
      kind: "rail",
      slot: "right",
      column: true,
      rect: { x: 164, y: 28, width: 148, height: 176 },
    });
  });
});

describe("popover slot around the rail", () => {
  const slot = (
    rail: MirrorRect,
    overrides: Partial<Parameters<typeof derivePopoverSlot>[0]> = {},
  ) =>
    derivePopoverSlot({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      rail,
      ...overrides,
    });

  test("a top rail near the safe top moves the card below", () => {
    const result = slot({ x: 16, y: 67, width: 361, height: 56 });
    expect(result).toMatchObject({ kind: "card", placement: "below" });
  });

  test("a right column puts the card on its left", () => {
    const result = slot(
      { x: 1186, y: 8, width: 148, height: 884 },
      {
        window: { width: 1350, height: 900 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      },
    );
    expect(result).toMatchObject({ kind: "card", placement: "left" });
  });

  test("a bottom rail keeps the card above it", () => {
    const result = slot({ x: 16, y: 750, width: 361, height: 56 });
    expect(result).toMatchObject({ kind: "card", placement: "above" });
  });

  test("a deck that leaves no clear side is unreachable, never a covered sheet", () => {
    const result = slot(
      { x: 16, y: 750, width: 361, height: 56 },
      {
        inputDeck: { x: 0, y: 0, width: 393, height: 820 },
      },
    );
    expect(result).toBeNull();
  });

  test("a book slot stays on its side of the crease", () => {
    const result = slot(
      { x: 16, y: 750, width: 361, height: 56 },
      {
        window: { width: 1080, height: 1920 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
        bounds: { x: 0, y: 0, width: 526, height: 1920 },
      },
    );
    expect(result).toMatchObject({ kind: "card" });
    if (result?.kind === "card") {
      expect(result.rect.x + result.rect.width).toBeLessThanOrEqual(526);
    }
  });

  test("a safe area too small for a card is unreachable", () => {
    const result = slot(
      { x: 16, y: 10, width: 100, height: 20 },
      {
        window: { width: 120, height: 90 },
        safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      },
    );
    expect(result).toBeNull();
  });
});
