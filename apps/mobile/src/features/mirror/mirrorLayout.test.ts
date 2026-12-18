/**
 * Vectors for `deriveMirrorLayout` across phone, iPad, Duo, Galaxy and keyboard-up postures:
 * behaviour only, posture, which rects exist, crease clearance, capsule mode and safe-area/
 * keyboard offsets, with no source-text assertions.
 */

import { describe, expect, test } from "vite-plus/test";

import {
  deriveAnchorPane,
  deriveInactivePanelPadding,
  deriveInactivePanelSlot,
  deriveMirrorLayout,
  deriveMirrorMenuRect,
  derivePopoverSlot,
  deriveRailPickerBounds,
  floatingCapsuleBottom,
  galaxyPictureSpansWindow,
  isDeckPanelReachable,
  MIRROR_MENU_MIN_HEIGHT,
  splitAtFoldRenders,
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

  test("book with no angle: the capsule and popover keep one page of the fold", () => {
    const layout = deriveMirrorLayout({
      ...duoOpen,
      hinge: {
        orientation: "vertical",
        bent: null,
        rect: { x: 671, y: 0, width: 8, height: 900 },
      },
    });
    expect(layout.posture).toBe("book");
    expect(layout.deckRect).toBeNull();
    expect(layout.capsule.mode).toBe("floating");
    // Crease centre 675 is past the window's, so the controls take the left page.
    expect(layout.capsule.side).toBe("left");
    expect(layout.popoverBounds).toEqual({ x: 0, y: 0, width: 663, height: 900 });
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

describe("inactive panel slot", () => {
  // The Duo chrome plans the picture to end at the rail: 951 wide with an
  // 84 pt right inset leaves 811. A page with no rail drawn may use the safe
  // content, not the empty rail column.
  const planned: MirrorRect = { x: 0, y: 0, width: 811, height: 669 };

  test("a hidden rail recovers its column up to the local safe edge", () => {
    const recovered = deriveInactivePanelSlot({
      slot: planned,
      window: { width: 951 },
      safeRight: 84,
      rail: null,
    });
    expect(recovered).toEqual({ ...planned, width: 867 });
    // Right inset zero: the whole 56 pt column comes back.
    expect(
      deriveInactivePanelSlot({
        slot: { ...planned, width: 613 },
        window: { width: 669 },
        safeRight: 0,
        rail: null,
      }).width,
    ).toBe(669);
    // The retired floating capsule draws nothing, so only the safe bottom is
    // left to pad - not its old 56 pt row.
    expect(
      deriveInactivePanelPadding({
        window: { width: 951, height: 669 },
        safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
        slot: recovered,
        hinge: null,
      }),
    ).toEqual({ top: 0, right: 0, bottom: 34, left: 0 });
  });

  test("a drawn rail keeps its column and the slot never passes the safe edge", () => {
    expect(
      deriveInactivePanelSlot({
        slot: planned,
        window: { width: 951 },
        safeRight: 84,
        rail: { x: 811, y: 0, width: 140, height: 669 },
      }),
    ).toEqual(planned);
    // A slot already at the safe edge is neither widened nor pushed past it.
    const edge: MirrorRect = { ...planned, width: 867 };
    expect(
      deriveInactivePanelSlot({
        slot: edge,
        window: { width: 951 },
        safeRight: 84,
        rail: null,
      }),
    ).toEqual(edge);
  });
});

describe("horizontal Duo with the software keyboard", () => {
  // The reported posture: 669 × 951, division 455.5…495.5, keyboard 460.
  const fixture = {
    window: { width: 669, height: 951 },
    safeArea: { top: 82, bottom: 34, left: 0, right: 0 },
    hinge: {
      orientation: "horizontal" as const,
      bent: null,
      rect: { x: 0, y: 455.5, width: 669, height: 40 },
    },
    screenReader: false,
    keyboardHeight: 460,
  };
  const rail: MirrorRect = { x: 613, y: 0, width: 56, height: 951 };
  const display: MirrorRect = { x: 619, y: 175, width: 44, height: 44 };
  // The split's lower pane, fully covered by the keyboard.
  const coveredDeck: MirrorRect = { x: 0, y: 503.5, width: 669, height: 0 };
  const slotIn = (bounds: MirrorRect | readonly MirrorRect[]) =>
    derivePopoverSlot({
      window: fixture.window,
      safeArea: fixture.safeArea,
      rail: display,
      bounds,
      keyboardHeight: fixture.keyboardHeight,
    });

  test("M1: a covered lower pane keeps Display reachable from the upper pane", () => {
    // The lower pane alone cannot draw the card: this is the reported loss.
    expect(slotIn(coveredDeck)).toBeNull();
    const bounds = deriveRailPickerBounds({
      ...fixture,
      trigger: display,
      rail,
      fallback: coveredDeck,
    });
    // The trigger's pane comes first; the covered pane follows with no height.
    expect(bounds[0]).toEqual({ x: 0, y: 82, width: 613, height: 365.5 });
    expect(bounds[1]?.height).toBe(0);
    const slot = slotIn(bounds);
    expect(slot).toMatchObject({ kind: "card", placement: "below" });
    if (slot?.kind === "card") {
      // The card stays in the clear pane, above the crease and left of the rail.
      expect(slot.rect.y).toBeGreaterThanOrEqual(82);
      expect(slot.rect.y + slot.rect.height).toBeLessThanOrEqual(455.5);
      expect(slot.rect.x + slot.rect.width).toBeLessThanOrEqual(613);
    }
  });

  test("failure: a covered lower pane hides the Split at fold switch", () => {
    expect(splitAtFoldRenders(fixture)).toBe(false);
    // With the keyboard gone the split has a deck again, so the switch returns.
    expect(splitAtFoldRenders({ ...fixture, keyboardHeight: 0 })).toBe(true);
  });

  test("M2: a reported left rail bounds the card from its inner edge", () => {
    const leftRail: MirrorRect = { x: 0, y: 0, width: 56, height: 951 };
    const leftDisplay: MirrorRect = { x: 0, y: 175, width: 44, height: 44 };
    const bounds = deriveRailPickerBounds({
      ...fixture,
      trigger: leftDisplay,
      rail: leftRail,
      edge: "left",
      fallback: coveredDeck,
    });
    // The pane starts after the rail and keeps the whole safe right, not a
    // zero-width sliver on the rail's far side.
    expect(bounds[0]).toEqual({ x: 56, y: 82, width: 613, height: 365.5 });
    expect(bounds[0]?.width).toBeGreaterThan(0);
  });

  test("M3: without a horizontal fold a left rail trims the fallback's left", () => {
    const fallback: MirrorRect = { x: 0, y: 82, width: 669, height: 835 };
    const bounds = deriveRailPickerBounds({
      window: fixture.window,
      safeArea: fixture.safeArea,
      hinge: null,
      keyboardHeight: 0,
      trigger: display,
      rail: { x: 0, y: 0, width: 56, height: 951 },
      edge: "left",
      fallback,
    });
    expect(bounds).toEqual([{ x: 56, y: 82, width: 613, height: 835 }]);
  });
});

describe("inactive panel padding", () => {
  const window = { width: 393, height: 852 };
  const safeArea = { top: 59, bottom: 34, left: 0, right: 0 };
  // A slot already below the bar: nothing of the safe top is left to pad.
  const slot: MirrorRect = { x: 0, y: 119, width: 393, height: 600 };

  test("a slot inside the safe area needs no padding", () => {
    expect(deriveInactivePanelPadding({ window, safeArea, slot, hinge: null })).toEqual({
      top: 0,
      right: 0,
      bottom: 0,
      left: 0,
    });
  });

  test("a slot that reaches every edge pads the safe remainders", () => {
    const full: MirrorRect = { x: 0, y: 0, width: 393, height: 852 };
    expect(deriveInactivePanelPadding({ window, safeArea, slot: full, hinge: null })).toEqual({
      top: 59,
      right: 0,
      bottom: 34,
      left: 0,
    });
  });

  test("the floating capsule reserves the foot of the slot", () => {
    const capsule = {
      mode: "floating" as const,
      bottom: floatingCapsuleBottom(safeArea.bottom),
      height: 56,
      side: null,
    };
    const tall: MirrorRect = { ...slot, height: 700 };
    // Capsule top: 852 - 46 - 56 = 750; the slot ends at 819.
    const padding = deriveInactivePanelPadding({
      window,
      safeArea,
      slot: tall,
      hinge: null,
      capsule,
    });
    expect(padding.bottom).toBe(819 - 750);
  });

  test("a docked capsule lives outside the slot and reserves nothing", () => {
    const capsule = { mode: "docked" as const, bottom: 0, height: 56, side: null };
    const padding = deriveInactivePanelPadding({ window, safeArea, slot, hinge: null, capsule });
    expect(padding.bottom).toBe(0);
  });

  test("the input deck reserves the foot it covers", () => {
    const padding = deriveInactivePanelPadding({
      window,
      safeArea,
      slot,
      hinge: null,
      inputDeck: { x: 0, y: 500, width: 393, height: 300 },
    });
    expect(padding.bottom).toBe(719 - 500);
  });

  test("a rail crossing the slot pads its side", () => {
    const padding = deriveInactivePanelPadding({
      window,
      safeArea,
      slot: { x: 0, y: 0, width: 393, height: 852 },
      hinge: null,
      rail: { x: 340, y: 0, width: 53, height: 852 },
    });
    expect(padding.right).toBe(53);
  });

  test("a vertical crease keeps the panel on the capsule's side", () => {
    const hinge = {
      orientation: "vertical" as const,
      bent: true,
      rect: { x: 500, y: 0, width: 10, height: 900 },
    };
    const wide = { width: 1000, height: 900 };
    const edges = { top: 0, bottom: 0, left: 0, right: 0 };
    const full: MirrorRect = { x: 0, y: 0, width: 1000, height: 900 };
    const capsule = { mode: "floating" as const, bottom: 40, height: 56, side: "right" as const };
    // creaseRight = 500 + 10 + 8, so the panel starts right of the hinge.
    expect(
      deriveInactivePanelPadding({ window: wide, safeArea: edges, slot: full, hinge, capsule })
        .left,
    ).toBe(518);
    expect(
      deriveInactivePanelPadding({
        window: wide,
        safeArea: edges,
        slot: full,
        hinge,
        capsule: { ...capsule, side: "left" },
      }).right,
    ).toBe(508);
  });

  test("a horizontal crease keeps the roomier half", () => {
    const hinge = {
      orientation: "horizontal" as const,
      bent: false,
      rect: { x: 0, y: 300, width: 1000, height: 10 },
    };
    // Above: 292. Below: 900 - 318 = 582. Keep below.
    const padding = deriveInactivePanelPadding({
      window: { width: 1000, height: 900 },
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      slot: { x: 0, y: 0, width: 1000, height: 900 },
      hinge,
    });
    expect(padding.top).toBe(318);
    expect(padding.bottom).toBe(0);
  });
});

describe("anchored menu beside the Duo rail", () => {
  test("uses the full height beside a low More button on the unfolded Duo", () => {
    const menu = deriveMirrorMenuRect({
      safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
      anchor: { x: 881, y: 422, width: 44, height: 44 },
      railX: 867,
      bottom: 635,
    });
    expect(menu.rect).toEqual({ x: 579, y: 195, width: 280, height: 440 });
  });

  test("keeps the whole card inward of the rail in the free area above the IME", () => {
    // Compact Duo landscape: the key strip ends the free area at y 148.
    const menu = deriveMirrorMenuRect({
      safeArea: { top: 0, bottom: 21, left: 0, right: 59 },
      anchor: { x: 735, y: 95, width: 44, height: 44 },
      railX: 729,
      bottom: 148,
    });
    expect(menu.cramped).toBe(false);
    // Ends one 8 pt gap before the rail, never over it.
    expect(menu.rect.x + menu.rect.width).toBe(729 - 8);
    expect(menu.rect.y).toBeGreaterThanOrEqual(8);
    expect(menu.rect.y + menu.rect.height).toBeLessThanOrEqual(148);
    expect(menu.rect.height).toBeGreaterThanOrEqual(MIRROR_MENU_MIN_HEIGHT);
  });

  test("asks for the IME instead of a sliver, and never enters the key strip", () => {
    // The sideways cover with a 306 pt IME: the old anchor math left 23 pt.
    const tight = deriveMirrorMenuRect({
      safeArea: { top: 0, bottom: 34, left: 84, right: 0 },
      anchor: { x: 628, y: 55, width: 44, height: 44 },
      railX: 622,
      bottom: 108,
    });
    expect(tight.cramped).toBe(true);
    // The contiguous free area, not the 23 pt anchor sliver.
    expect(tight.rect.height).toBe(100);
    expect(tight.rect.y + tight.rect.height).toBeLessThanOrEqual(108);

    // A roomy side must still be clamped to the side actually used.
    const below = deriveMirrorMenuRect({
      safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
      anchor: { x: 817, y: 237, width: 44, height: 44 },
      railX: 811,
      bottom: 469,
    });
    expect(below.rect.y + below.rect.height).toBeLessThanOrEqual(469);
  });
});

describe("menu anchor pane", () => {
  test("keeps More on the upper pane of a tabletop fold", () => {
    const hinge = {
      orientation: "horizontal" as const,
      bent: true,
      rect: { x: 0, y: 420, width: 712, height: 8 },
    };
    const anchor = { x: 652, y: 28, width: 44, height: 52 };
    const pane = deriveAnchorPane({
      window: { width: 712, height: 844 },
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      anchor,
      hinge,
    });
    expect(pane.y).toBe(24);
    expect(pane.y + pane.height).toBe(412);
    const menu = deriveMirrorMenuRect({
      safeArea: { top: 24, bottom: 16, left: 0, right: 0 },
      anchor,
      railX: 712,
      bottom: 828,
      bounds: pane,
    });
    expect(menu.rect.y).toBeGreaterThanOrEqual(24);
    expect(menu.rect.y + menu.rect.height).toBeLessThanOrEqual(412);
    expect(menu.rect.height).toBeLessThanOrEqual(324);
  });
});

test("the capsule labels follow the Android width class", () => {
  const at = (width: number) =>
    deriveMirrorLayout({ ...phone, window: { width, height: 900 } }).capsule.labels;
  expect(at(599)).toBe(false);
  expect(at(600)).toBe(true);
});

describe("the Galaxy picture spanning the window", () => {
  const base = {
    platform: "android" as const,
    hinge: null,
    inputDeck: null,
    screenReader: false,
  };

  test("the flat inner screen spans the window with the chrome over it", () => {
    // No IME or key-strip input exists: both float over the picture's foot
    // instead of shrinking it into a letterboxed box.
    expect(galaxyPictureSpansWindow(base)).toBe(true);
  });

  test("a fold, a deck or a screen reader keeps the chrome's slot", () => {
    expect(
      galaxyPictureSpansWindow({
        ...base,
        hinge: {
          orientation: "vertical",
          bent: true,
          rect: { x: 400, y: 0, width: 8, height: 800 },
        },
      }),
    ).toBe(false);
    expect(
      galaxyPictureSpansWindow({ ...base, inputDeck: { x: 0, y: 500, width: 752, height: 300 } }),
    ).toBe(false);
    expect(galaxyPictureSpansWindow({ ...base, screenReader: true })).toBe(false);
  });

  test("only the Galaxy: an iOS window keeps its reserved bands", () => {
    expect(galaxyPictureSpansWindow({ ...base, platform: "ios" })).toBe(false);
  });
});
