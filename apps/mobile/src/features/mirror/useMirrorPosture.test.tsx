/**
 * Mounted delivery path for the Android fold signal: the real
 * `AndroidHingeObserver` (fake native view for `T3FoldPosture`) feeds the real
 * `useMirrorPosture` hook, and `deriveMirrorLayout` turns each delivery into a
 * posture. A crease must span the window it claims; metrics use their bounds.
 */

import { act, useState } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Hinge } from "../../native/AndroidHingeObserver";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorLayout } from "./mirrorLayout.ts";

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
import { deriveMirrorLayout } from "./mirrorLayout.ts";
import { useMirrorPosture } from "./useMirrorPosture";

const SAFE_AREA = { top: 24, bottom: 24, left: 0, right: 0 };

function metricsWith(overrides: Partial<NativeLayoutMetrics>): NativeLayoutMetrics {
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

function setup(options: { metrics?: NativeLayoutMetrics | null } = {}) {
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
  let latest: MirrorLayout | null = null;

  function Probe() {
    const [hinge, setHinge] = useState<Hinge | null>(null);
    const posture = useMirrorPosture(options.metrics ?? null, hinge);
    latest = deriveMirrorLayout({
      window: viewport,
      safeArea: SAFE_AREA,
      hinge: posture,
      screenReader: false,
      keyboardHeight: 0,
      splitAtFold: true,
    });
    return <AndroidHingeObserver onChange={setHinge} />;
  }

  return {
    layout(): MirrorLayout {
      if (latest === null) throw new Error("layout never rendered");
      return latest;
    },
    deliver(event: Record<string, unknown>) {
      const onHingeChange = native.props?.onHingeChange as
        | ((payload: { nativeEvent: Record<string, unknown> }) => void)
        | undefined;
      act(() => {
        onHingeChange?.({ nativeEvent: event });
      });
    },
    async render() {
      await act(async () => root.render(<Probe />));
    },
    /** Rotates the window and re-renders; the delivered hinge state is kept. */
    async rotate(width: number, height: number) {
      viewport.width = width;
      viewport.height = height;
      await act(async () => root.render(<Probe />));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("delivers a horizontal crease into the laptop layout and clears back to flat", async () => {
  const harness = setup();
  await harness.render();
  expect(harness.layout().posture).toBe("flat");

  harness.deliver({
    orientation: "horizontal",
    x: 0,
    y: 420,
    width: 800,
    height: 24,
    // Window-space origin differs from the stage-space one: the layout must
    // use the view-space rectangle (y 420), never the window one (460).
    windowX: 0,
    windowY: 460,
  });
  const laptop = harness.layout();
  expect(laptop.posture).toBe("laptop");
  expect(laptop.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 388 });
  expect(laptop.deckRect).not.toBeNull();
  expect(laptop.capsule.mode).toBe("docked");

  harness.deliver({});
  const flat = harness.layout();
  expect(flat.posture).toBe("flat");
  expect(flat.deckRect).toBeNull();
  expect(flat.capsule.mode).toBe("floating");
  expect(flat.pictureRect).toEqual({ x: 0, y: 24, width: 800, height: 1152 });
  await harness.dispose();
});

it("replaces a horizontal crease with a vertical one instead of keeping it", async () => {
  const harness = setup();
  await harness.render();

  harness.deliver({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  expect(harness.layout().posture).toBe("laptop");

  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  const book = harness.layout();
  expect(book.posture).toBe("book");
  expect(book.deckRect).toBeNull();
  // Hinge centre 312 is left of the window centre, so the capsule lives right.
  expect(book.capsule.side).toBe("right");
  await harness.dispose();
});

it("drops a stale horizontal crease after rotation until the next report", async () => {
  const harness = setup();
  await harness.render();

  harness.deliver({ orientation: "horizontal", x: 0, y: 420, width: 800, height: 24 });
  expect(harness.layout().posture).toBe("laptop");

  await harness.rotate(1200, 800);
  // The old crease is 800 wide and no longer spans the 1200 window: flat for
  // this frame is the intended transient.
  const stale = harness.layout();
  expect(stale.posture).toBe("flat");
  expect(stale.deckRect).toBeNull();

  harness.deliver({ orientation: "horizontal", x: 0, y: 320, width: 1200, height: 24 });
  const fresh = harness.layout();
  expect(fresh.posture).toBe("laptop");
  expect(fresh.pictureRect.height).toBe(320 - 8 - 24);
  await harness.dispose();
});

it("drops a stale vertical crease after rotation until the next report", async () => {
  const harness = setup();
  await harness.render();

  harness.deliver({ orientation: "vertical", x: 300, y: 0, width: 24, height: 1200 });
  expect(harness.layout().posture).toBe("book");

  await harness.rotate(1200, 800);
  // The old crease is 1200 tall, taller than the 800 window after rotation.
  expect(harness.layout().posture).toBe("flat");

  harness.deliver({ orientation: "vertical", x: 500, y: 0, width: 24, height: 800 });
  expect(harness.layout().posture).toBe("book");
  await harness.dispose();
});

it("ignores a metrics region spanning both axes instead of classifying by check order", async () => {
  const harness = setup({
    metrics: metricsWith({
      reservedRegions: [
        // Covers the whole metrics bounds: both half-window checks match.
        { kind: "division", x: 0, y: 0, width: 800, height: 1200 },
        { kind: "division", x: 0, y: 400, width: 800, height: 24 },
      ],
    }),
  });
  await harness.render();

  const laptop = harness.layout();
  expect(laptop.posture).toBe("laptop");
  // The second region is the hinge: the first was skipped, not classified.
  expect(laptop.pictureRect.height).toBe(400 - 8 - 24);
  await harness.dispose();
});

it("classifies a metrics region against the metrics' own bounds, not the window", async () => {
  const harness = setup({
    metrics: metricsWith({
      width: 400,
      reservedRegions: [{ kind: "division", x: 0, y: 400, width: 399, height: 24 }],
    }),
  });
  await harness.render();

  // 399 spans the 400-wide metrics bounds but not the 800-wide window.
  const laptop = harness.layout();
  expect(laptop.posture).toBe("laptop");
  expect(laptop.pictureRect.height).toBe(400 - 8 - 24);
  await harness.dispose();
});
