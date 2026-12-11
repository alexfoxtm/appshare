/**
 * Mounted delivery path for the Android fold signal: the real
 * `AndroidHingeObserver` component (with a fake native view standing in for
 * `T3FoldPosture`) feeds the real `useMirrorPosture` hook, and
 * `deriveMirrorLayout` turns each delivery into a posture.
 *
 * Not a pure-layout duplicate: the event travels through the native callback
 * adaptation into hook state. One horizontal crease must reach the laptop
 * layout using the stage-space rectangle, and the empty clear must restore
 * flat. A later vertical crease must replace the horizontal one, never stack.
 */

import { act, useState } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { Hinge } from "../../native/AndroidHingeObserver";
import type { MirrorLayout } from "./mirrorLayout.ts";

const native = vi.hoisted(() => ({
  props: null as null | Record<string, unknown>,
}));

vi.mock("expo", () => ({
  requireNativeView: () => (props: Record<string, unknown>) => {
    native.props = props;
    return null;
  },
}));

vi.mock("react-native", () => ({
  Platform: { OS: "android", isPad: false },
  useWindowDimensions: () => ({ width: 800, height: 1200, fontScale: 1 }),
}));

import { AndroidHingeObserver } from "../../native/AndroidHingeObserver.android";
import { deriveMirrorLayout } from "./mirrorLayout.ts";
import { useMirrorPosture } from "./useMirrorPosture";

const WINDOW = { width: 800, height: 1200 };
const SAFE_AREA = { top: 24, bottom: 24, left: 0, right: 0 };

function setup() {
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
    const posture = useMirrorPosture(null, hinge);
    latest = deriveMirrorLayout({
      window: WINDOW,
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
