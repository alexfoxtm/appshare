/**
 * Vectors for `deriveMirrorLayout`: phone portrait and landscape, iPad full
 * and 1/3 split, Duo folded / flat / laptop (bent null, toggle on and off),
 * Galaxy folded / unfolded flat / tabletop / book, and keyboard up.
 *
 * Behaviour only: posture, which rects exist, crease clearance, capsule mode
 * and safe-area/ keyboard offsets. No source-text assertions.
 */

import { describe, expect, test } from "vite-plus/test";

import { deriveMirrorLayout, type MirrorLayoutInput } from "./mirrorLayout.ts";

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
