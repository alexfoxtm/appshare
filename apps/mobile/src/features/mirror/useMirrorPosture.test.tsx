/**
 * Mounted delivery path for the Android fold signal: the real
 * `AndroidHingeObserver` (fake native view for `T3FoldPosture`) feeds the real
 * `useMirrorPosture` hook, and `deriveMirrorLayout` turns
 * each delivery into a posture, a picture/deck plan and a control rail.
 *
 * These are transition tests, not one-shot vectors: one mounted tree is walked
 * flat -> book -> tabletop -> laptop -> flat (and rotated in between) while
 * every step re-checks what the previous posture could leave behind. The hinge
 * is replaced, never merged; the picture, deck, popover and rail stay inside
 * the window and off the 8pt crease band; the split toggle only matters when
 * the crease has no angle; an empty event clears back to flat. A crease must
 * span the window it claims, so a report from before a rotation is dropped
 * instead of being read as a new posture.
 */

import { act, useState } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Hinge } from "../../native/AndroidHingeObserver";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import {
  deriveMirrorLayout,
  MIRROR_HINGE_CLEARANCE,
  type MirrorHinge,
  type MirrorLayout,
  type MirrorRect,
} from "./mirrorLayout.ts";

const native = vi.hoisted(() => ({
  props: null as null | Record<string, unknown>,
}));

// Mutable so a test can rotate the window between renders; the hook reads it
// on every render, like `useWindowDimensions` after a device rotation.
const viewport = vi.hoisted(() => ({ width: 800, height: 1200 }));

vi.mock("expo", () => ({
  requireNativeView: () => (props: Record<string, unknown>) => {
    native.props = props;
    return null;
  },
}));

vi.mock("react-native", () => ({
  Platform: { OS: "android", isPad: false },
  useWindowDimensions: () => ({ width: viewport.width, height: viewport.height, fontScale: 1 }),
}));

import { AndroidHingeObserver } from "../../native/AndroidHingeObserver.android";
import { useMirrorPosture } from "./useMirrorPosture";

const SAFE_AREA = { top: 24, bottom: 24, left: 0, right: 0 };
/** The capsule the rail plans around; the stage measures the real one. */
const CAPSULE = { height: 56, width: 360 };

function metricsWith(overrides: Partial<NativeLayoutMetrics> = {}): NativeLayoutMetrics {
  return {
    width: viewport.width,
    height: viewport.height,
    horizontalSizeClass: "regular",
    verticalBarEdge: "none",
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    reservedRegions: [],
    ...overrides,
  };
}

function setup(options: { splitAtFold?: boolean } = {}) {
  // Each test starts portrait; a rotation in one test must not leak into the next.
  viewport.width = 800;
  viewport.height = 1200;
  const document = { nodeType: 9, addEventListener() {}, removeEventListener() {} };
  const container = {
    nodeType: 1,
    tagName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    addEventListener() {},
    removeEventListener() {},
  };
  vi.stubGlobal("document", document);
  vi.stubGlobal("window", { document, HTMLIFrameElement: EventTarget });
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const root = createRoot(container as unknown as HTMLElement);
  let latest: {
    layout: MirrorLayout;
    hinge: MirrorHinge | null;
  } | null = null;
  let controls: {
    setMetrics: (metrics: NativeLayoutMetrics | null) => void;
    setSplitAtFold: (on: boolean) => void;
    setKeyboard: (height: number) => void;
  } | null = null;

  function Probe() {
    const [hinge, setHinge] = useState<Hinge | null>(null);
    const [metrics, setMetrics] = useState<NativeLayoutMetrics | null>(null);
    const [splitAtFold, setSplitAtFold] = useState(options.splitAtFold ?? true);
    const [keyboard, setKeyboard] = useState(0);
    const posture = useMirrorPosture(metrics, hinge);
    const layout = deriveMirrorLayout({
      window: viewport,
      safeArea: SAFE_AREA,
      hinge: posture,
      screenReader: false,
      keyboardHeight: keyboard,
      splitAtFold,
    });
    latest = { layout, hinge: posture };
    controls = { setMetrics, setSplitAtFold, setKeyboard };
    return <AndroidHingeObserver onChange={setHinge} />;
  }

  return {
    layout(): MirrorLayout {
      if (latest === null) throw new Error("layout never rendered");
      return latest.layout;
    },
    hinge(): MirrorHinge | null {
      if (latest === null) throw new Error("layout never rendered");
      return latest.hinge;
    },
    capsule(): MirrorLayout["capsule"] {
      if (latest === null) throw new Error("layout never rendered");
      return latest.layout.capsule;
    },
    deliver(event: Record<string, unknown>) {
      const onHingeChange = native.props?.onHingeChange as
        | ((payload: { nativeEvent: Record<string, unknown> }) => void)
        | undefined;
      act(() => {
        onHingeChange?.({ nativeEvent: event });
      });
    },
    async setMetrics(metrics: NativeLayoutMetrics | null) {
      await act(async () => controls?.setMetrics(metrics));
    },
    async toggleSplitAtFold(on: boolean) {
      await act(async () => controls?.setSplitAtFold(on));
    },
    async setKeyboard(height: number) {
      await act(async () => controls?.setKeyboard(height));
    },
    /** Changes the window like a Fold switch; the delivered hinge state is kept. */
    async resize(width: number, height: number) {
      viewport.width = width;
      viewport.height = height;
      await act(async () => root.render(<Probe />));
    },
    /** Rotates the window and re-renders; the delivered hinge state is kept. */
    async rotate() {
      await this.resize(viewport.height, viewport.width);
    },
    async render() {
      await act(async () => root.render(<Probe />));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

const intersects = (a: MirrorRect, b: MirrorRect): boolean =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/** Every planned rectangle is a real rectangle inside the current window. */
function expectInWindow(rect: MirrorRect): void {
  expect(rect.x).toBeGreaterThanOrEqual(0);
  expect(rect.y).toBeGreaterThanOrEqual(0);
  expect(rect.width).toBeGreaterThanOrEqual(0);
  expect(rect.height).toBeGreaterThanOrEqual(0);
  expect(rect.x + rect.width).toBeLessThanOrEqual(viewport.width);
  expect(rect.y + rect.height).toBeLessThanOrEqual(viewport.height);
}

/**
 * The capsule's planned band fits the window. Its x is the stage's business
 * now, so the pure plan is checked on the fields it owns: width and bottom
 * offset, both bounded by the window.
 */
function expectCapsuleInWindow(layout: MirrorLayout): void {
  expect(layout.capsule.maxWidth).toBeGreaterThanOrEqual(0);
  expect(layout.capsule.maxWidth).toBeLessThanOrEqual(viewport.width);
  expect(layout.capsule.bottom).toBeGreaterThanOrEqual(0);
  expect(layout.capsule.bottom + CAPSULE.height).toBeLessThanOrEqual(viewport.height);
}

/**
 * The capsule never sits on the crease. Book keeps it on the far side of a
 * vertical crease; a horizontal crease docks it in the deck, which is itself
 * checked off the crease.
 */
function expectCapsuleOffCrease(layout: MirrorLayout, hinge: MirrorHinge | null): void {
  if (hinge === null) return;
  if (hinge.orientation === "vertical") {
    const creaseCenter = hinge.rect.x + hinge.rect.width / 2;
    expect(layout.capsule.side).toBe(creaseCenter < viewport.width / 2 ? "right" : "left");
    return;
  }
  expect(layout.capsule.mode).toBe("docked");
  expect(layout.deckRect).not.toBeNull();
  expectOffCrease(layout.deckRect as MirrorRect, hinge);
}

/** Nothing may sit on the crease: the hinge rectangle plus 8pt each side. */
function expectOffCrease(rect: MirrorRect, hinge: MirrorHinge | null): void {
  if (hinge === null) return;
  const band: MirrorRect = {
    x: hinge.rect.x - MIRROR_HINGE_CLEARANCE,
    y: hinge.rect.y - MIRROR_HINGE_CLEARANCE,
    width: hinge.rect.width + MIRROR_HINGE_CLEARANCE * 2,
    height: hinge.rect.height + MIRROR_HINGE_CLEARANCE * 2,
  };
  expect(intersects(rect, band)).toBe(false);
}

it("walks flat -> book -> tabletop -> laptop -> flat replacing the hinge each time", async () => {
  const harness = setup();
  await harness.render();

  // Flat: no hinge, one full picture inside the safe area.
  let layout = harness.layout();
  expect(layout.posture).toBe("flat");
  expect(harness.hinge()).toBeNull();
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 1152 });
  expect(layout.deckRect).toBeNull();
  expectInWindow(layout.pictureRect);
  expectCapsuleInWindow(harness.layout());

  // Book: a vertical crease left of centre keeps the capsule on the right.
  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  layout = harness.layout();
  expect(harness.hinge()).toEqual({
    orientation: "vertical",
    bent: true,
    rect: { x: 300, y: 0, width: 24, height: 1200 },
  });
  expect(layout.posture).toBe("book");
  expect(layout.deckRect).toBeNull();
  expect(layout.capsule).toMatchObject({ mode: "floating", side: "right", maxWidth: 436 });
  expect(layout.popoverBounds).toEqual({ x: 332, y: 24, width: 468, height: 1152 });
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 1152 });
  expectInWindow(layout.pictureRect);
  expectInWindow(layout.popoverBounds);
  expectCapsuleInWindow(harness.layout());
  // Book deliberately keeps one picture across both screens; the rail and the
  // card area are the surfaces that must stay on their side of the crease.
  expectCapsuleOffCrease(harness.layout(), harness.hinge());
  expectOffCrease(layout.popoverBounds, harness.hinge());

  // Tabletop: a horizontal crease. The book hinge must be gone, not merged.
  harness.deliver({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  layout = harness.layout();
  expect(harness.hinge()).toEqual({
    orientation: "horizontal",
    bent: true,
    rect: { x: 0, y: 420, width: 800, height: 24 },
  });
  expect(layout.posture).toBe("laptop");
  expect(layout.capsule).toMatchObject({ mode: "docked", side: null });
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 388 });
  expect(layout.deckRect).toEqual({ x: 0, y: 452, width: 800, height: 724 });
  expect(layout.popoverBounds).toEqual(layout.deckRect);
  expectInWindow(layout.pictureRect);
  expectInWindow(layout.deckRect as MirrorRect);
  expectCapsuleInWindow(harness.layout());
  expectOffCrease(layout.pictureRect, harness.hinge());
  expectOffCrease(layout.deckRect as MirrorRect, harness.hinge());
  expectCapsuleOffCrease(harness.layout(), harness.hinge());

  // Laptop: same orientation, lower crease; the picture follows the new y.
  harness.deliver({ orientation: "horizontal", x: 0, y: 700, width: 800, height: 24 });
  layout = harness.layout();
  expect(harness.hinge()?.rect).toEqual({ x: 0, y: 700, width: 800, height: 24 });
  expect(layout.posture).toBe("laptop");
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 668 });
  expect(layout.deckRect).toEqual({ x: 0, y: 732, width: 800, height: 444 });
  expectInWindow(layout.pictureRect);
  expectInWindow(layout.deckRect as MirrorRect);
  expectOffCrease(layout.pictureRect, harness.hinge());
  expectOffCrease(layout.deckRect as MirrorRect, harness.hinge());

  // Clear: back to flat, no deck, no side.
  harness.deliver({});
  layout = harness.layout();
  expect(harness.hinge()).toBeNull();
  expect(layout.posture).toBe("flat");
  expect(layout.deckRect).toBeNull();
  expect(layout.capsule).toMatchObject({ mode: "floating", side: null });
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 1152 });
  await harness.dispose();
});

it("rotates mid-posture: the stale crease is dropped and the next report lays out the swapped window", async () => {
  const harness = setup();
  await harness.render();
  harness.deliver({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  expect(harness.layout().posture).toBe("laptop");

  await harness.rotate(); // 1200 x 800
  // The 800-wide crease no longer spans the 1200-wide window: flat for this
  // frame instead of a laptop built from the old orientation.
  let layout = harness.layout();
  expect(harness.hinge()).toBeNull();
  expect(layout.posture).toBe("flat");
  expect(layout.deckRect).toBeNull();
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 1200, height: 752 });
  expectInWindow(layout.pictureRect);
  expectCapsuleInWindow(harness.layout());

  // The next native report spans the rotated window.
  harness.deliver({ orientation: "horizontal", x: 0, y: 320, width: 1200, height: 24 });
  layout = harness.layout();
  expect(layout.posture).toBe("laptop");
  expect(layout.pictureRect).toEqual({ x: 0, y: 24, width: 1200, height: 288 });
  expect(layout.deckRect).toEqual({ x: 0, y: 352, width: 1200, height: 424 });
  expectInWindow(layout.pictureRect);
  expectInWindow(layout.deckRect as MirrorRect);
  expectOffCrease(layout.pictureRect, harness.hinge());
  expectOffCrease(layout.deckRect as MirrorRect, harness.hinge());
  expectCapsuleOffCrease(harness.layout(), harness.hinge());

  // Rotating back with the landscape crease is stale again.
  await harness.rotate(); // 800 x 1200
  expect(harness.layout().posture).toBe("flat");

  // A book crease that spans the portrait window restores a posture.
  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  expect(harness.layout().posture).toBe("book");
  await harness.dispose();
});

it("drops an out-of-order pre-rotation report instead of reading it as a new posture", async () => {
  const harness = setup();
  await harness.render();
  await harness.rotate(); // 1200 x 800
  harness.deliver({ orientation: "horizontal", x: 0, y: 320, width: 1200, height: 24 });
  expect(harness.layout().posture).toBe("laptop");

  // A queued event from the portrait orientation arrives late: 1200 tall in
  // an 800-tall window. It must not become a book posture, and it must not
  // keep the old laptop hinge either; the hook keeps no history.
  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  const stale = harness.layout();
  expect(harness.hinge()).toBeNull();
  expect(stale.posture).toBe("flat");
  expect(stale.deckRect).toBeNull();
  expect(stale.capsule.side).toBeNull();
  expectInWindow(stale.pictureRect);
  expectCapsuleInWindow(harness.layout());

  // The next report for the current window restores book.
  harness.deliver({ orientation: "vertical", x: 500, y: 0, width: 24, height: 800 });
  const book = harness.layout();
  expect(book.posture).toBe("book");
  // Hinge centre 512 is left of the 600 window centre, so the capsule lives right.
  expect(book.capsule.side).toBe("right");
  expect(book.popoverBounds).toEqual({ x: 532, y: 24, width: 668, height: 752 });
  expectInWindow(book.popoverBounds);
  expectOffCrease(book.popoverBounds, harness.hinge());
  expectCapsuleOffCrease(harness.layout(), harness.hinge());
  await harness.dispose();
});

it("moves the book capsule and card to the other side when the crease crosses the centre", async () => {
  const harness = setup();
  await harness.render();
  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  expect(harness.layout().capsule.side).toBe("right");
  expect(harness.layout().popoverBounds).toEqual({ x: 332, y: 24, width: 468, height: 1152 });

  harness.deliver({ orientation: "vertical", x: 700, y: 0, width: 24, height: 1200 });
  const book = harness.layout();
  expect(book.posture).toBe("book");
  expect(book.capsule.side).toBe("left");
  expect(book.popoverBounds).toEqual({ x: 0, y: 24, width: 692, height: 1152 });
  expectInWindow(book.popoverBounds);
  expectOffCrease(book.popoverBounds, harness.hinge());
  expectCapsuleOffCrease(harness.layout(), harness.hinge());

  harness.deliver({});
  expect(harness.layout().posture).toBe("flat");
  await harness.dispose();
});

it("reads splitAtFold only while the crease has no angle", async () => {
  const harness = setup();
  await harness.render();

  // A bent Android hinge always splits: the toggle cannot turn it off.
  harness.deliver({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  const bent = harness.layout();
  expect(bent.posture).toBe("laptop");
  await harness.toggleSplitAtFold(false);
  expect(harness.layout()).toEqual(bent);

  // Clear the bent hinge; a metrics division has no angle on iOS, so the
  // toggle decides then.
  harness.deliver({});
  await harness.setMetrics(
    metricsWith({
      reservedRegions: [{ kind: "division", x: 0, y: 420, width: 800, height: 24 }],
    }),
  );
  expect(harness.layout().posture).toBe("flat"); // the toggle is still off
  await harness.toggleSplitAtFold(true);
  expect(harness.layout().posture).toBe("laptop");
  await harness.toggleSplitAtFold(false);
  expect(harness.layout().posture).toBe("flat");

  // A vertical crease without an angle is delivered, but never becomes book:
  // book needs a bent signal, so neither toggle state changes the posture.
  await harness.setMetrics(
    metricsWith({
      reservedRegions: [{ kind: "division", x: 300, y: 0, width: 24, height: 1200 }],
    }),
  );
  expect(harness.hinge()).toEqual({
    orientation: "vertical",
    bent: null,
    rect: { x: 300, y: 0, width: 24, height: 1200 },
  });
  expect(harness.layout().posture).toBe("flat");
  await harness.toggleSplitAtFold(true);
  expect(harness.layout().posture).toBe("flat");
  await harness.dispose();
});

it("classifies a metrics region against the metrics' own bounds, not the window", async () => {
  const harness = setup();
  await harness.render();
  await harness.setMetrics(
    metricsWith({
      width: 400,
      reservedRegions: [{ kind: "division", x: 0, y: 400, width: 399, height: 24 }],
    }),
  );
  // 399 spans the 400-wide metrics bounds but not the 800-wide window.
  const layout = harness.layout();
  expect(layout.posture).toBe("laptop");
  expect(layout.pictureRect.height).toBe(400 - 8 - 24);
  await harness.dispose();
});

it("ignores a metrics region spanning both axes instead of classifying by check order", async () => {
  const harness = setup();
  await harness.render();
  await harness.setMetrics(
    metricsWith({
      reservedRegions: [
        // Covers the whole metrics bounds: both half-window checks match.
        { kind: "division", x: 0, y: 0, width: 800, height: 1200 },
        { kind: "division", x: 0, y: 400, width: 800, height: 24 },
      ],
    }),
  );
  const layout = harness.layout();
  expect(layout.posture).toBe("laptop");
  // The second region is the hinge: the first was skipped, not classified.
  expect(layout.pictureRect.height).toBe(400 - 8 - 24);
  await harness.dispose();
});

it("switches cover -> inner -> cover mid-session and re-resolves every step", async () => {
  const harness = setup();
  await harness.render();
  // Cover portrait, the rail spec §7's folded Galaxy.
  await harness.resize(360, 840);
  expect(harness.layout().posture).toBe("flat");
  expect(harness.layout().pictureRect).toEqual({ x: 0, y: 24, width: 360, height: 792 });

  // Unfold: the crease spans the inner window, so it is a book.
  await harness.resize(712, 844);
  harness.deliver({ orientation: "vertical", x: 356, y: 0, width: 24, height: 844 });
  let layout = harness.layout();
  expect(harness.hinge()).toEqual({
    orientation: "vertical",
    bent: true,
    rect: { x: 356, y: 0, width: 24, height: 844 },
  });
  expect(layout.posture).toBe("book");
  expectInWindow(layout.pictureRect);
  expectInWindow(layout.popoverBounds);
  expectCapsuleOffCrease(layout, harness.hinge());

  // Fold back to the cover: the inner crease no longer spans this window and
  // is dropped, instead of keeping a book built for the other display.
  await harness.resize(360, 840);
  expect(harness.hinge()).toBeNull();
  layout = harness.layout();
  expect(layout.posture).toBe("flat");
  expect(layout.deckRect).toBeNull();
  expectInWindow(layout.pictureRect);
  expectCapsuleInWindow(layout);

  // With the keyboard open the switch keeps the lift and the picture bounds.
  await harness.setKeyboard(336);
  const lifted = harness.capsule().bottom;
  expect(lifted).toBe(36 + 336);
  await harness.resize(712, 844);
  harness.deliver({ orientation: "vertical", x: 356, y: 0, width: 24, height: 844 });
  expect(harness.layout().posture).toBe("book");
  expect(harness.capsule().bottom).toBe(lifted);
  expectCapsuleInWindow(harness.layout());
  await harness.dispose();
});
