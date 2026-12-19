/**
 * The immersive hooks: the status bar option follows the picture on iOS and is never
 * touched on Android, the Android bars hide with the picture and follow the app state,
 * and the inset hold keeps the layout still across a hide while letting a new geometry
 * and the keyboard's edge through. Rendered through react-dom with the repo's minimal
 * DOM stub, like the other mounted mobile tests.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, test, vi } from "vite-plus/test";

const platform = vi.hoisted(() => ({ os: "ios" }));
const writer = vi.hoisted(() => ({ setOptions: vi.fn() }));
const appState = vi.hoisted(() => {
  const listeners = new Set<(state: string) => void>();
  return {
    currentState: "active",
    listeners,
    emit(state: string) {
      appState.currentState = state;
      for (const listener of listeners) listener(state);
    },
  };
});
const native = vi.hoisted(() => ({ setSystemBarsHidden: vi.fn() }));
const nativeState = vi.hoisted(() => ({
  module: "present" as "present" | "missing" | "outdated",
}));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
  AppState: {
    get currentState() {
      return appState.currentState;
    },
    addEventListener: (_type: string, listener: (state: string) => void) => {
      appState.listeners.add(listener);
      return { remove: () => appState.listeners.delete(listener) };
    },
  },
}));
vi.mock("@react-navigation/native", () => ({
  useNavigation: () => ({ setOptions: writer.setOptions }),
}));
vi.mock("expo", () => ({
  requireOptionalNativeModule: () => {
    if (platform.os !== "android") return null;
    if (nativeState.module === "missing") return null;
    if (nativeState.module === "outdated") return {};
    return native;
  },
}));

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorInsetEdges } from "./mirrorImmersive.ts";
import {
  useAndroidSystemBarsHidden,
  useMirrorImmersiveStatusBar,
  useMirrorInsetHold,
} from "./useMirrorImmersive";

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
  native.setSystemBarsHidden.mockClear();
  nativeState.module = "present";
  appState.currentState = "active";
  appState.listeners.clear();
});

test("iOS hides the bar with the picture and restores it after", async () => {
  const harness = setup();
  await harness.render(<StatusProbe hidden />);
  expect(writer.setOptions).toHaveBeenLastCalledWith({ statusBarHidden: true });
  await harness.render(<StatusProbe hidden={false} />);
  expect(writer.setOptions).toHaveBeenLastCalledWith({ statusBarHidden: false });
  await harness.dispose();
});

test("Android writes no status bar option", async () => {
  platform.os = "android";
  const harness = setup();
  await harness.render(<StatusProbe hidden />);
  expect(writer.setOptions).not.toHaveBeenCalled();
  await harness.dispose();
});

function BarsProbe({ hidden }: { hidden: boolean }) {
  useAndroidSystemBarsHidden(hidden);
  return null;
}

test("Android hides both bars with the picture and gives them back when it ends", async () => {
  platform.os = "android";
  const harness = setup();
  await harness.render(<BarsProbe hidden />);
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(true);
  await harness.render(<BarsProbe hidden={false} />);
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(false);
  await harness.dispose();
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(false);
});

test("a background shows the bars and the return hides them again", async () => {
  platform.os = "android";
  const harness = setup();
  await harness.render(<BarsProbe hidden />);
  await act(async () => appState.emit("background"));
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(false);
  await act(async () => appState.emit("active"));
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(true);
  await harness.dispose();
});

test("iOS never touches the Android bars", async () => {
  const harness = setup();
  await harness.render(<BarsProbe hidden />);
  expect(native.setSystemBarsHidden).not.toHaveBeenCalled();
  await harness.dispose();
});

test.each([
  ["no native module", "missing"],
  ["an older build without setSystemBarsHidden", "outdated"],
] as const)(
  "Android without a usable bars controller (%s) leaves the window bars alone",
  async (_label, module) => {
    platform.os = "android";
    nativeState.module = module;
    const harness = setup();
    await harness.render(<BarsProbe hidden />);
    expect(native.setSystemBarsHidden).not.toHaveBeenCalled();
    expect(appState.listeners.size).toBe(0);
    await harness.dispose();
    expect(native.setSystemBarsHidden).not.toHaveBeenCalled();
  },
);

test.each(["background", "inactive"])(
  "Android mounting while %s keeps the bars shown until active",
  async (state) => {
    platform.os = "android";
    appState.currentState = state;
    const harness = setup();
    await harness.render(<BarsProbe hidden />);
    expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(false);
    await act(async () => appState.emit("active"));
    expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(true);
    await harness.dispose();
  },
);

test("unmount stops following app state and restores the bars", async () => {
  platform.os = "android";
  const harness = setup();
  await harness.render(<BarsProbe hidden />);
  expect(appState.listeners.size).toBe(1);
  native.setSystemBarsHidden.mockClear();
  await harness.dispose();
  expect(native.setSystemBarsHidden).toHaveBeenCalledTimes(1);
  expect(native.setSystemBarsHidden).toHaveBeenLastCalledWith(false);
  expect(appState.listeners.size).toBe(0);
  appState.emit("background");
  expect(native.setSystemBarsHidden).toHaveBeenCalledTimes(1);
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
  keyboardOwnsBottom?: boolean;
}) {
  const held = useMirrorInsetHold({
    ...props,
    keyboardOwnsBottom: props.keyboardOwnsBottom ?? false,
  });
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
      keyboardOwnsBottom
    />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 59, bottom: 300, left: 0, right: 84 });
  await harness.dispose();
});

test("the bottom bar room is held across the hide like the other edges", async () => {
  const harness = setup();
  await harness.render(
    <HoldProbe geometry="390x844" insets={shown} metrics={null} barsHidden={false} />,
  );
  // The navigation bar hide drops the bottom inset to zero.
  await harness.render(
    <HoldProbe geometry="390x844" insets={{ ...hidden, bottom: 0 }} metrics={null} barsHidden />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 59, bottom: 34, left: 0, right: 84 });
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

test("a keyboard height is not remembered as bar room through the hook", async () => {
  const harness = setup();
  await harness.render(
    <HoldProbe
      geometry="390x844"
      insets={{ ...shown, bottom: 300 }}
      metrics={null}
      barsHidden={false}
      keyboardOwnsBottom
    />,
  );
  expect(records.at(-1)?.insets).toEqual({ ...shown, bottom: 300 });
  await harness.render(
    <HoldProbe geometry="390x844" insets={shown} metrics={null} barsHidden={false} />,
  );
  await harness.render(
    <HoldProbe geometry="390x844" insets={{ ...hidden, bottom: 0 }} metrics={null} barsHidden />,
  );
  expect(records.at(-1)?.insets).toEqual({ top: 59, bottom: 34, left: 0, right: 84 });
  await harness.dispose();
});
