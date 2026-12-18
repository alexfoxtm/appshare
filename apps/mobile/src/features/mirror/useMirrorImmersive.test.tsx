/**
 * The two immersive hooks: the status bar option follows the picture on iOS and is never
 * touched on Android, and the inset hold keeps the layout still across a hide while letting a
 * new geometry and the keyboard's edge through. Rendered through react-dom with the repo's
 * minimal DOM stub, like the other mounted mobile tests.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, test, vi } from "vite-plus/test";

const platform = vi.hoisted(() => ({ os: "ios" }));
const writer = vi.hoisted(() => ({ setOptions: vi.fn() }));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
}));
vi.mock("@react-navigation/native", () => ({
  useNavigation: () => ({ setOptions: writer.setOptions }),
}));

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorInsetEdges } from "./mirrorImmersive.ts";
import { useMirrorImmersiveStatusBar, useMirrorInsetHold } from "./useMirrorImmersive";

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
  return {
    async render(node: ReactNode) {
      await act(async () => root.render(node));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

function StatusProbe({ hidden }: { hidden: boolean }) {
  useMirrorImmersiveStatusBar(hidden);
  return null;
}

beforeEach(() => {
  platform.os = "ios";
  writer.setOptions.mockClear();
});

test("iOS hides the bar with the picture and restores it after", async () => {
  const harness = setup();
  await harness.render(<StatusProbe hidden />);
  expect(writer.setOptions).toHaveBeenLastCalledWith({ statusBarHidden: true });
  await harness.render(<StatusProbe hidden={false} />);
  expect(writer.setOptions).toHaveBeenLastCalledWith({ statusBarHidden: false });
  await harness.dispose();
});

test("Android writes nothing: its path waits for a device pass", async () => {
  platform.os = "android";
  const harness = setup();
  await harness.render(<StatusProbe hidden />);
  expect(writer.setOptions).not.toHaveBeenCalled();
  await harness.dispose();
});

const shown = { top: 59, bottom: 34, left: 0, right: 84 };
const hidden = { top: 0, bottom: 34, left: 0, right: 0 };

function metrics(safeArea: MirrorInsetEdges): NativeLayoutMetrics {
  return {
    width: 390,
    height: 844,
    hasHinge: true,
    horizontalSizeClass: "compact",
    verticalBarEdge: "none",
    safeArea,
    reservedRegions: [],
  };
}

const records: Array<{
  insets: MirrorInsetEdges;
  metrics: NativeLayoutMetrics | null;
  barsAway: boolean;
}> = [];

function HoldProbe(props: {
  geometry: string;
  insets: MirrorInsetEdges;
  metrics: NativeLayoutMetrics | null;
  barsHidden: boolean;
}) {
  const held = useMirrorInsetHold(props);
  records.push(held);
  return null;
}

beforeEach(() => {
  records.length = 0;
});

test("the hold keeps the bar's room across a hide and the keyboard's edge passes", async () => {
  const harness = setup();
  const withBar = metrics(shown);
  await harness.render(
    <HoldProbe geometry="390x844" insets={shown} metrics={withBar} barsHidden={false} />,
  );
  await harness.render(
    <HoldProbe geometry="390x844" insets={hidden} metrics={metrics(hidden)} barsHidden />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 59, bottom: 34, left: 0, right: 84 });
  expect(records.at(-1)?.metrics).toBe(withBar);
  expect(records.at(-1)?.barsAway).toBe(true);
  await harness.render(
    <HoldProbe
      geometry="390x844"
      insets={{ ...hidden, bottom: 300 }}
      metrics={metrics(hidden)}
      barsHidden
    />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 59, bottom: 300, left: 0, right: 84 });
  await harness.dispose();
});

test("a rotation while the bar stays hidden keeps it away", async () => {
  const harness = setup();
  await harness.render(
    <HoldProbe geometry="390x844" insets={shown} metrics={null} barsHidden={false} />,
  );
  await harness.render(<HoldProbe geometry="390x844" insets={hidden} metrics={null} barsHidden />);
  expect(records.at(-1)?.barsAway).toBe(true);
  // The rotated window reports insets the hidden bar already gave up.
  await harness.render(<HoldProbe geometry="844x390" insets={hidden} metrics={null} barsHidden />);
  expect(records.at(-1)?.barsAway).toBe(true);
  await harness.dispose();
});

test("a new geometry drops the hold", async () => {
  const harness = setup();
  await harness.render(
    <HoldProbe geometry="390x844" insets={shown} metrics={null} barsHidden={false} />,
  );
  await harness.render(
    <HoldProbe
      geometry="844x390"
      insets={{ top: 0, bottom: 21, left: 59, right: 59 }}
      metrics={null}
      barsHidden={false}
    />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 0, bottom: 21, left: 59, right: 59 });
  await harness.dispose();
});
