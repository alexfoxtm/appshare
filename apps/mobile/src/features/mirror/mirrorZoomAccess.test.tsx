/**
 * The viewport coalescer through the real hook: a burst publishes once with
 * the newest value, while a gesture clear, retirement or unmount drops the
 * buffered publish instead of letting it land later.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  AppShareMirrorViewHandle,
  Viewport,
} from "../../../modules/appshare-mirror/src/index.ts";
import { MIRROR_VIEWPORT_PUBLISH_MS } from "./mirrorViewportPublish.ts";
import { useMirrorZoomAccess } from "./mirrorZoomAccess.ts";

vi.mock("react-native", () => ({
  AccessibilityInfo: { announceForAccessibility: () => {} },
}));
vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));

const viewport = (next: Partial<Viewport>): Viewport => ({
  pictureReady: true,
  zoom: 2,
  minZoom: 1,
  coverZoom: 2,
  maxZoom: 10,
  canZoom: true,
  pan: { x: 0, y: 0 },
  pane: { width: 390, height: 500 },
  picture: { width: 900, height: 600 },
  fitted: { width: 390, height: 260 },
  visible: { x: 0, y: 0, width: 1, height: 1 },
  isFit: false,
  isCover: true,
  fitAvailable: true,
  gesture: "idle",
  ...next,
});

function setup() {
  vi.useFakeTimers();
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
  const token = { owner: "owner", gen: 3, macId: "mac" };
  const view = {} as AppShareMirrorViewHandle;
  let latest: ReturnType<typeof useMirrorZoomAccess> | null = null;
  let retire: (() => void) | null = null;
  let renders = 0;

  function Probe() {
    renders++;
    latest = useMirrorZoomAccess({
      macId: "mac",
      owner: "owner",
      generation: 3,
      busy: false,
      windowShare: false,
      captureToken: () => token,
      isRouteActive: () => true,
      subscribeToRouteInactive: (retireRoute) => {
        retire = retireRoute;
        return () => {
          retire = null;
        };
      },
      setNotice: () => {},
    });
    return null;
  }

  return {
    root,
    renders: () => renders,
    hook(): ReturnType<typeof useMirrorZoomAccess> {
      if (latest === null) throw new Error("hook never rendered");
      return latest;
    },
    async render() {
      await act(async () => root.render(<Probe />));
      await act(async () => latest!.ref(view));
    },
    async record(...reports: Viewport[]) {
      await act(async () => {
        for (const report of reports) latest!.record(report);
      });
    },
    async retire() {
      await act(async () => retire?.());
    },
    async advance() {
      await act(async () => vi.advanceTimersByTime(MIRROR_VIEWPORT_PUBLISH_MS));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
      vi.useRealTimers();
    },
  };
}

it("publishes one viewport per window: the newest of N records", async () => {
  const ui = setup();
  try {
    await ui.render();
    const settled = ui.renders();
    await ui.record(viewport({ zoom: 2 }), viewport({ zoom: 3 }), viewport({ zoom: 4 }));
    // Nothing landed yet: the switch still has no viewport to show.
    expect(ui.hook().scale).toBe(1);
    expect(ui.renders()).toBe(settled);
    await ui.advance();
    // One publish for the whole burst, carrying the newest value.
    expect(ui.renders()).toBe(settled + 1);
    expect(ui.hook().scale).toBe(4);
  } finally {
    await ui.dispose();
  }
});

it("a gesture clear cancels the pending publish", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.record(viewport({ zoom: 3 }));
    await ui.record(viewport({ zoom: 1, gesture: "pinching" }));
    const cleared = ui.renders();
    await ui.advance();
    expect(ui.renders()).toBe(cleared);
    expect(ui.hook().scale).toBe(1);
  } finally {
    await ui.dispose();
  }
});

it("route retirement cancels the pending publish", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.record(viewport({ zoom: 3 }));
    await ui.retire();
    const retired = ui.renders();
    await ui.advance();
    expect(ui.renders()).toBe(retired);
    expect(ui.hook().scale).toBe(1);
  } finally {
    await ui.dispose();
  }
});

it("unmount clears the pending timer", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.record(viewport({ zoom: 3 }));
    expect(vi.getTimerCount()).toBe(1);
    await act(async () => ui.root.unmount());
    expect(vi.getTimerCount()).toBe(0);
  } finally {
    vi.unstubAllGlobals();
    vi.useRealTimers();
  }
});
