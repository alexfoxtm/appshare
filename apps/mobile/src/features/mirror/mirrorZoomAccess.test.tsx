/**
 * The Mirror zoom accessibility contract: a command that changes nothing says
 * which limit it hit, a real change says the value reached, a stale mount or an
 * inactive route runs nothing, busy refuses, a native refusal becomes a notice,
 * and only a known reduce-motion-off preference animates.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import type {
  AppShareMirrorViewHandle,
  Viewport,
} from "../../../modules/appshare-mirror/src/index.ts";

const native = vi.hoisted(() => ({
  announce: vi.fn(),
  isReduceMotionEnabled: vi.fn<() => Promise<boolean>>(),
  addEventListener: vi.fn(() => ({ remove: vi.fn() })),
}));

vi.mock("react-native", () => ({
  AccessibilityInfo: {
    announceForAccessibility: native.announce,
    isReduceMotionEnabled: native.isReduceMotionEnabled,
    addEventListener: native.addEventListener,
  },
}));

vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));

import { MIRROR_RECHOICE_SETTLE_MS, useMirrorZoomAccess } from "./mirrorZoomAccess.ts";

type Token = { macId: string; gen: number; owner: string | undefined };
type Props = Parameters<typeof useMirrorZoomAccess>[0];

function viewport(overrides: Partial<Viewport> = {}): Viewport {
  return {
    pictureReady: true,
    zoom: 1,
    minZoom: 1,
    coverZoom: 1.5,
    maxZoom: 4,
    canZoom: true,
    pan: { x: 0, y: 0 },
    pane: { width: 400, height: 600 },
    picture: { width: 1200, height: 1800 },
    fitted: { width: 400, height: 600 },
    visible: { x: 0, y: 0, width: 1, height: 1 },
    isFit: true,
    isCover: false,
    fitAvailable: true,
    gesture: "idle",
    ...overrides,
  };
}

function renderHook<T>(hook: () => T) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const result = { current: undefined as T };
  function Probe() {
    result.current = hook();
    return null;
  }
  return {
    result,
    async mount() {
      await act(async () => root.render(<Probe />));
    },
    async update() {
      await act(async () => root.render(<Probe />));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

async function setup(options: { reduceMotion?: boolean | "unknown"; token?: Token } = {}) {
  native.announce.mockClear();
  native.isReduceMotionEnabled.mockReset();
  native.addEventListener.mockClear();

  if (options.reduceMotion === "unknown") {
    native.isReduceMotionEnabled.mockRejectedValue(new Error("unavailable"));
  } else {
    native.isReduceMotionEnabled.mockResolvedValue(options.reduceMotion ?? true);
  }

  const token = { current: options.token ?? { macId: "mac-a", gen: 1, owner: "owner-a" } };
  const route = { active: true };
  let retire: ((reason: "blur" | "background" | "stopped") => void) | null = null;
  const notice = vi.fn();
  const view = {
    getViewport: vi.fn(),
    fit: vi.fn(),
    setZoom: vi.fn(),
    zoomBy: vi.fn(),
    fill: vi.fn(),
    trackpadEvent: vi.fn(),
  } satisfies AppShareMirrorViewHandle;

  const props: Props = {
    macId: "mac-a",
    owner: "owner-a",
    generation: 1,
    busy: false,
    windowShare: false,
    display: "compact",
    captureToken: () => token.current,
    isRouteActive: () => route.active,
    subscribeToRouteInactive: (retireRoute) => {
      retire = retireRoute;
      return () => {
        retire = null;
      };
    },
    setNotice: notice,
  };

  const rendered = renderHook(() => useMirrorZoomAccess(props));
  await rendered.mount();

  return {
    ...rendered,
    props,
    token,
    route,
    view,
    notice,
    retireRoute: () => retire?.("blur"),
  };
}

type Environment = Awaited<ReturnType<typeof setup>>;

async function show(env: Environment, next: Viewport = viewport()) {
  await act(async () => env.result.current.ref(env.view));
  await act(async () => env.result.current.record(next));
}

async function run(env: Environment, action: "fit" | "fill" | "zoomIn" | "zoomOut") {
  await act(async () => {
    await env.result.current.run(action);
  });
}

test("a command that changes nothing announces the limit it hit", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    const maximum = viewport({ zoom: 4, maxZoom: 4, isFit: false, isCover: true });
    env.view.zoomBy.mockResolvedValue(maximum);
    await show(env, maximum);
    await run(env, "zoomIn");
    expect(native.announce.mock.calls).toEqual([["Already at maximum zoom"]]);

    const fit = viewport();
    env.view.zoomBy.mockResolvedValue(fit);
    await show(env, fit);
    await run(env, "zoomOut");
    // A zoom-out at Fit is the isFit branch, not a generic "no change".
    expect(native.announce.mock.calls).toEqual([["Already at maximum zoom"], ["Already fit"]]);
  } finally {
    await env.dispose();
  }
});

test("a real change announces the value it reached", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    await show(env);

    const mid = viewport({ zoom: 1.5, isFit: false });
    env.view.zoomBy.mockResolvedValue(mid);
    await run(env, "zoomIn");
    expect(native.announce).toHaveBeenLastCalledWith("150%");

    const maximum = viewport({ zoom: 4, maxZoom: 4, isFit: false, isCover: true });
    env.view.zoomBy.mockResolvedValue(maximum);
    await run(env, "zoomIn");
    expect(native.announce).toHaveBeenLastCalledWith("Maximum zoom, 400%");

    env.view.fit.mockResolvedValue(viewport());
    await run(env, "fit");
    expect(native.announce).toHaveBeenLastCalledWith("Fit");
  } finally {
    await env.dispose();
  }
});

test("a stale mount token or an inactive route runs nothing", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    await show(env);
    env.view.zoomBy.mockResolvedValue(viewport({ zoom: 2, isFit: false }));

    env.token.current = { macId: "mac-a", gen: 2, owner: "owner-a" };
    await run(env, "zoomIn");
    expect(env.view.zoomBy).not.toHaveBeenCalled();
    expect(native.announce).not.toHaveBeenCalled();

    env.token.current = { macId: "mac-a", gen: 1, owner: "owner-a" };
    env.route.active = false;
    await run(env, "zoomIn");
    expect(env.view.zoomBy).not.toHaveBeenCalled();
    expect(native.announce).not.toHaveBeenCalled();

    // The route's own retirement drops the mount even after it turns active again.
    env.route.active = true;
    await act(async () => env.retireRoute());
    await run(env, "zoomIn");
    expect(env.view.zoomBy).not.toHaveBeenCalled();
    expect(native.announce).not.toHaveBeenCalled();
  } finally {
    await env.dispose();
  }
});

test("busy refuses the access actions; a window share keeps them and names Fit window", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    await show(env, viewport({ zoom: 2, isFit: false, isCover: true }));

    env.props.busy = true;
    await env.update();
    expect(env.result.current.actions).toBeUndefined();
    await run(env, "zoomIn");
    expect(env.view.zoomBy).not.toHaveBeenCalled();

    env.props.busy = false;
    env.props.windowShare = true;
    await env.update();
    expect(env.result.current.fitLabel).toBe("Fit window");
    expect(env.result.current.actions?.map((action) => action.label)).toContain("Fit window");

    env.view.fit.mockResolvedValue(viewport());
    await run(env, "fit");
    expect(env.view.fit).toHaveBeenCalledWith({ animated: false });
  } finally {
    await env.dispose();
  }
});

test("a display change that keeps the pane stops holding the switch", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    env.props.keepMode = true;
    await env.update();
    await show(env, viewport());
    expect(env.result.current.mode).toBe("fit");

    vi.useFakeTimers();
    env.props.display = "expanded";
    await env.update();
    // A fold reports the old pane first; the switch holds while panes move.
    await act(async () => env.result.current.record(viewport()));
    await act(async () => {
      vi.advanceTimersByTime(MIRROR_RECHOICE_SETTLE_MS);
    });
    // The pane never changed, so the re-choice ends and the switch reads again.
    await act(async () =>
      env.result.current.record(viewport({ zoom: 2, isFit: false, isCover: true })),
    );
    expect(env.result.current.mode).toBe("fill");
  } finally {
    vi.useRealTimers();
    await env.dispose();
  }
});

test("a native refusal becomes the mirror error notice, not an announcement", async () => {
  const env = await setup({ reduceMotion: true });
  try {
    await show(env);
    env.view.zoomBy.mockRejectedValue({
      code: "noPicture",
      message: "There is no picture to zoom.",
    });
    await run(env, "zoomIn");
    expect(env.notice).toHaveBeenCalledWith("There is no picture yet.");
    expect(native.announce).not.toHaveBeenCalled();
  } finally {
    await env.dispose();
  }
});

test.each([
  { preference: false, animated: true },
  { preference: true, animated: false },
  { preference: "unknown" as const, animated: false },
])(
  "reduce motion $preference asks the zoom command to animate: $animated",
  async ({ preference, animated }) => {
    const env = await setup({ reduceMotion: preference });
    try {
      await show(env);
      env.view.zoomBy.mockResolvedValue(viewport({ zoom: 2, isFit: false }));
      await run(env, "zoomIn");
      expect(env.view.zoomBy).toHaveBeenCalledWith(2, { animated });
    } finally {
      await env.dispose();
    }
  },
);
