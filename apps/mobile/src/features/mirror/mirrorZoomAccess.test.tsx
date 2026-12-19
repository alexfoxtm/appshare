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

async function setup(
  options: {
    reduceMotion?: boolean | "unknown";
    token?: Token;
    rememberedMode?: Props["rememberedMode"] | undefined;
    onRememberMode?: Props["onRememberMode"] | undefined;
    windowShare?: boolean;
  } = {},
) {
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
    windowShare: options.windowShare ?? false,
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
    ...(options.rememberedMode === undefined ? {} : { rememberedMode: options.rememberedMode }),
    ...(options.onRememberMode === undefined ? {} : { onRememberMode: options.onRememberMode }),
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

function deferredViewport() {
  let resolve!: (value: Viewport) => void;
  const promise = new Promise<Viewport>((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

const restoreCases: ReadonlyArray<{
  readonly name: string;
  readonly rememberedMode: "fit" | "fill";
  readonly windowShare: boolean;
  readonly settled: Viewport;
  readonly command: "fit" | "fill" | null;
  readonly after: Viewport;
}> = [
  {
    name: "a remembered Fill starts the native Fill from a settled Fit viewport",
    rememberedMode: "fill",
    windowShare: false,
    settled: viewport(),
    command: "fill",
    after: viewport({ zoom: 1.5, isFit: false, isCover: true }),
  },
  {
    name: "a remembered Fit returns from an auto-started cover",
    rememberedMode: "fit",
    windowShare: false,
    settled: viewport({ zoom: 1.5, isFit: false, isCover: true }),
    command: "fit",
    after: viewport(),
  },
  {
    name: "a remembered Fill never crops a window share",
    rememberedMode: "fill",
    windowShare: true,
    settled: viewport({ zoom: 1.5, isFit: false, isCover: true }),
    command: "fit",
    after: viewport(),
  },
  {
    name: "a viewport already in the remembered mode sends no command",
    rememberedMode: "fill",
    windowShare: false,
    settled: viewport({ zoom: 1.5, isFit: false, isCover: true }),
    command: null,
    after: viewport({ zoom: 1.5, isFit: false, isCover: true }),
  },
];

test.each(restoreCases)(
  "$name",
  async ({ rememberedMode, windowShare, settled, command, after }) => {
    const onRememberMode = vi.fn();
    const env = await setup({ reduceMotion: true, rememberedMode, onRememberMode, windowShare });
    try {
      const pending = command === null ? null : deferredViewport();
      if (command === "fit") env.view.fit.mockReturnValueOnce(pending!.promise);
      else if (command === "fill") env.view.fill.mockReturnValueOnce(pending!.promise);
      await show(env, settled);
      if (command === null) {
        expect(env.view.fit).not.toHaveBeenCalled();
        expect(env.view.fill).not.toHaveBeenCalled();
      } else {
        const view = command === "fit" ? env.view.fit : env.view.fill;
        const other = command === "fit" ? env.view.fill : env.view.fit;
        expect(view).toHaveBeenCalledExactlyOnceWith({ animated: false });
        expect(other).not.toHaveBeenCalled();
        await act(async () => {
          pending!.resolve(after);
          await Promise.resolve();
        });
      }
      expect(onRememberMode).not.toHaveBeenCalled();
    } finally {
      await env.dispose();
    }
  },
);

const retryCases: ReadonlyArray<{
  readonly name: string;
  readonly rememberedMode: "fill" | undefined;
  readonly busyBeforeViewport: boolean;
  readonly makeReady: (env: Environment) => Promise<void>;
}> = [
  {
    name: "when a busy session becomes ready",
    rememberedMode: "fill",
    busyBeforeViewport: true,
    makeReady: async (env) => {
      env.props.busy = false;
      await env.update();
    },
  },
  {
    name: "when the remembered mode loads after the viewport",
    rememberedMode: undefined,
    busyBeforeViewport: false,
    makeReady: async (env) => {
      env.props.rememberedMode = "fill";
      await env.update();
    },
  },
];

test.each(retryCases)(
  "applies a remembered Fill $name",
  async ({ rememberedMode, busyBeforeViewport, makeReady }) => {
    const onRememberMode = vi.fn();
    const env = await setup({ reduceMotion: true, rememberedMode, onRememberMode });
    try {
      if (busyBeforeViewport) {
        env.props.busy = true;
        await env.update();
      }
      await show(env, viewport());
      expect(env.view.fill).not.toHaveBeenCalled();
      const pending = deferredViewport();
      env.view.fill.mockReturnValueOnce(pending.promise);
      await makeReady(env);
      expect(env.view.fill).toHaveBeenCalledExactlyOnceWith({ animated: false });
      await act(async () => {
        pending.resolve(viewport({ zoom: 1.5, isFit: false, isCover: true }));
        await Promise.resolve();
      });
      expect(onRememberMode).not.toHaveBeenCalled();
    } finally {
      await env.dispose();
    }
  },
);

test("applies a remembered mode once per native view and again on a fresh view", async () => {
  const onRememberMode = vi.fn();
  const env = await setup({ reduceMotion: true, rememberedMode: "fill", onRememberMode });
  try {
    const first = deferredViewport();
    env.view.fill.mockReturnValueOnce(first.promise);
    await show(env, viewport());
    expect(env.view.fill).toHaveBeenCalledTimes(1);
    await act(async () => {
      first.resolve(viewport({ zoom: 1.5, isFit: false, isCover: true }));
      await Promise.resolve();
    });
    await act(async () => env.result.current.record(viewport()));
    expect(env.view.fill).toHaveBeenCalledTimes(1);

    const second = deferredViewport();
    env.view.fill.mockReturnValueOnce(second.promise);
    await show(env, viewport());
    expect(env.view.fill).toHaveBeenCalledTimes(2);
    await act(async () => {
      second.resolve(viewport({ zoom: 1.5, isFit: false, isCover: true }));
      await Promise.resolve();
    });
    expect(onRememberMode).not.toHaveBeenCalled();
  } finally {
    await env.dispose();
  }
});

const rememberActionCases: ReadonlyArray<{
  readonly name: string;
  readonly action: "fit" | "fill" | "zoomIn" | "zoomOut";
  readonly before: Viewport;
  readonly after: Viewport;
  readonly remembered: "fit" | "fill" | null;
}> = [
  {
    name: "Fill",
    action: "fill",
    before: viewport(),
    after: viewport({ zoom: 1.5, isFit: false, isCover: true }),
    remembered: "fill",
  },
  {
    name: "Fit",
    action: "fit",
    before: viewport({ zoom: 1.5, isFit: false, isCover: true }),
    after: viewport(),
    remembered: "fit",
  },
  {
    name: "Zoom in",
    action: "zoomIn",
    before: viewport(),
    after: viewport({ zoom: 2, isFit: false }),
    remembered: null,
  },
  {
    name: "Zoom out",
    action: "zoomOut",
    before: viewport({ zoom: 2, isFit: false }),
    after: viewport(),
    remembered: null,
  },
];

test.each(rememberActionCases)(
  "a person's $name remembers only Fit and Fill",
  async ({ action, before, after, remembered }) => {
    const onRememberMode = vi.fn();
    const env = await setup({ reduceMotion: true, onRememberMode });
    try {
      await show(env, before);
      if (action === "fit") env.view.fit.mockResolvedValue(after);
      else if (action === "fill") env.view.fill.mockResolvedValue(after);
      else env.view.zoomBy.mockResolvedValue(after);
      await run(env, action);
      if (remembered === null) expect(onRememberMode).not.toHaveBeenCalled();
      else expect(onRememberMode).toHaveBeenCalledExactlyOnceWith(remembered);
    } finally {
      await env.dispose();
    }
  },
);

test.each(["fit", "fill"] as const)("a refused %s is not remembered", async (action) => {
  const onRememberMode = vi.fn();
  const env = await setup({ reduceMotion: true, onRememberMode });
  try {
    await show(env, viewport({ zoom: 1.5, isFit: false, isCover: true }));
    env.view[action].mockRejectedValue({
      code: "noPicture",
      message: "There is no picture to zoom.",
    });
    await run(env, action);
    expect(onRememberMode).not.toHaveBeenCalled();
    expect(env.notice).toHaveBeenCalledWith("There is no picture yet.");
  } finally {
    await env.dispose();
  }
});
