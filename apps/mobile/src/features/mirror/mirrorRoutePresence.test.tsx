/**
 * The route's app-state wiring: one foreground interruption keeps the Mirror
 * stage (and so its authorized session) mounted. On iOS a real background or a
 * navigation blur retires it; on Android a pause keeps it until the Activity
 * stop.
 */

import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const state = vi.hoisted(() => ({
  appState: "active" as string,
  platform: "ios" as string,
  appListeners: new Set<(state: string) => void>(),
  activityListeners: new Set<() => void>(),
  navListeners: {} as Record<string, Set<() => void>>,
  mirrorAvailable: true,
  stageProps: null as null | {
    active: boolean;
    foreground: boolean;
    subscribeToRouteInactive: (retire: () => void) => () => void;
  },
  mounts: 0,
  unmounts: 0,
  consumeCalls: 0,
  heldSaves: [] as Array<{ macId: string; intent?: string; deadline: number }>,
  heldClears: 0,
  goBack: vi.fn(),
  texts: [] as string[],
  buttons: [] as Array<{ label: string; onPress: () => void }>,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeView: () => () => null,
}));

const navigation = {
  isFocused: () => true,
  canGoBack: () => true,
  goBack: state.goBack,
  addListener: (event: string, listener: () => void) => {
    const listeners = (state.navListeners[event] ??= new Set());
    listeners.add(listener);
    return () => listeners.delete(listener);
  },
};

vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => true,
  useNavigation: () => navigation,
}));

vi.mock("react-native", () => ({
  View: (props: { children?: unknown }) => props.children as never,
  ActivityIndicator: () => null,
  Platform: {
    get OS() {
      return state.platform;
    },
  },
  AppState: {
    get currentState() {
      return state.appState;
    },
    addEventListener: (_event: string, listener: (state: string) => void) => {
      state.appListeners.add(listener);
      return { remove: () => state.appListeners.delete(listener) };
    },
  },
}));

vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  getAppShareMirror: () => ({
    addListener: (event: string, listener: () => void) => {
      if (event !== "onActivityStopped") return { remove: () => {} };
      state.activityListeners.add(listener);
      return { remove: () => state.activityListeners.delete(listener) };
    },
  }),
  isHomeMirrorAvailable: async () => state.mirrorAvailable,
}));
vi.mock("../connection/savedMacs", () => ({
  consumeView: () => {
    state.consumeCalls += 1;
    return true;
  },
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: (props: { children?: unknown }) => {
    state.texts.push(String(props.children ?? ""));
    return null;
  },
}));
vi.mock("../../components/ui/Button", () => ({
  Button: (props: { label: string; onPress: () => void }) => {
    state.buttons.push({ label: props.label, onPress: props.onPress });
    return null;
  },
}));
vi.mock("./MirrorStage", async () => {
  const { useEffect } = await import("react");
  return {
    MirrorStage: (props: NonNullable<typeof state.stageProps>) => {
      state.stageProps = props;
      useEffect(() => {
        state.mounts += 1;
        return () => {
          state.unmounts += 1;
        };
      }, []);
      return null;
    },
  };
});
vi.mock("./mirrorHeldSession", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./mirrorHeldSession")>();
  return {
    ...actual,
    saveHeldMirrorSession: async (held: (typeof state.heldSaves)[number]) => {
      state.heldSaves.push(held);
    },
    clearHeldMirrorSession: async () => {
      state.heldClears += 1;
    },
  };
});

it("keeps the stage through a foreground interruption and retires on background", async () => {
  state.mirrorAvailable = true;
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

  try {
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    await act(async () => {
      root.render(
        createElement(MirrorRouteScreen, {
          route: {
            name: "Mirror",
            key: "mirror-1",
            params: { selection: { macId: "mac-1", revision: "r1" } },
          },
        } as never),
      );
    });
    const props = state.stageProps;
    if (props === null) throw new Error("MirrorStage never mounted");
    expect(props.active).toBe(true);
    expect(props.foreground).toBe(true);

    const retire = vi.fn();
    props.subscribeToRouteInactive(retire);

    // Notification panel / Control Centre / app-switcher preview: inactive.
    state.appState = "inactive";
    await act(async () => {
      for (const listener of state.appListeners) listener("inactive");
    });
    expect(state.stageProps?.active).toBe(false);
    expect(state.stageProps?.foreground).toBe(true);
    expect(retire).not.toHaveBeenCalled();

    // Back in front: the same stage props, interactive again, no retirement.
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.stageProps?.active).toBe(true);
    expect(state.stageProps?.foreground).toBe(true);
    expect(retire).not.toHaveBeenCalled();
    expect(state.unmounts).toBe(0);

    // A real background is still an end: the route un-admits and the stage
    // (with its authorized session) unmounts.
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    expect(retire).toHaveBeenCalledOnce();
    expect(state.unmounts).toBe(1);

    // A navigation blur ends it too, whatever the app state.
    for (const listener of state.navListeners["blur"] ?? []) listener();
    expect(retire).toHaveBeenCalledTimes(2);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
  }
});

it("states why Mirror is unavailable and offers only Back", async () => {
  state.mirrorAvailable = false;
  state.appState = "active";
  state.stageProps = null;
  state.mounts = 0;
  state.unmounts = 0;
  state.texts = [];
  state.buttons = [];
  state.goBack.mockClear();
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
  try {
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    await act(async () => {
      root.render(
        createElement(MirrorRouteScreen, {
          route: {
            name: "Mirror",
            key: "mirror-unavailable",
            params: { selection: { macId: "mac-1", revision: "r1" } },
          },
        } as never),
      );
    });
    // The capability read resolves after the effect's promise chain.
    await act(async () => {
      for (let index = 0; index < 4; index += 1) await Promise.resolve();
    });
    const copy = state.texts.join(" ");
    expect(copy).toContain("Mirror isn’t available");
    expect(copy).toContain("Open a saved Mac to start mirroring.");
    // The one action is the existing exit; no dead Retry appears.
    expect([...new Set(state.buttons.map((button) => button.label))]).toEqual(["Back"]);
    act(() => state.buttons[state.buttons.length - 1]?.onPress());
    expect(state.goBack).toHaveBeenCalledOnce();
    expect(state.mounts).toBe(0);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
  }
});

it("keeps the stage through an Android pause and retires on the Activity stop", async () => {
  state.platform = "android";
  state.appState = "active";
  state.appListeners.clear();
  state.activityListeners.clear();
  state.navListeners = {};
  state.mirrorAvailable = true;
  state.stageProps = null;
  state.mounts = 0;
  state.unmounts = 0;
  state.heldSaves = [];
  state.heldClears = 0;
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

  try {
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    await act(async () => {
      root.render(
        createElement(MirrorRouteScreen, {
          route: {
            name: "Mirror",
            key: "mirror-android",
            params: { selection: { macId: "mac-1", revision: "r1" } },
          },
        } as never),
      );
    });
    const props = state.stageProps;
    if (props === null) throw new Error("MirrorStage never mounted");
    expect(props.active).toBe(true);
    expect(props.foreground).toBe(true);

    const retire = vi.fn();
    props.subscribeToRouteInactive(retire);

    // A pause (split screen, pop-up, the shade): Android reports `background`
    // while the window stays visible, so the stage and session stay.
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    expect(state.stageProps?.active).toBe(true);
    expect(state.stageProps?.foreground).toBe(true);
    expect(retire).not.toHaveBeenCalled();
    expect(state.unmounts).toBe(0);
    // The Mac still holds the share, so the paused session is saved for a
    // relaunch that Android may force.
    expect(state.heldSaves).toHaveLength(1);
    expect(state.heldSaves[0]).toMatchObject({ macId: "mac-1", intent: "screen" });
    expect(state.heldClears).toBe(0);

    // The Activity stop is the real leave: the route un-admits and the stage
    // (with its authorized session) unmounts.
    await act(async () => {
      for (const listener of state.activityListeners) listener();
    });
    expect(retire).toHaveBeenCalledOnce();
    expect(state.unmounts).toBe(1);
    // A deliberate leave never redials on the next launch.
    expect(state.heldClears).toBe(1);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
  }
});

it("resumes the same press after an iOS background instead of saying unavailable", async () => {
  state.platform = "ios";
  state.appState = "active";
  state.appListeners.clear();
  state.activityListeners.clear();
  state.navListeners = {};
  state.mirrorAvailable = true;
  state.stageProps = null;
  state.mounts = 0;
  state.unmounts = 0;
  state.consumeCalls = 0;
  state.texts = [];
  state.buttons = [];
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

  try {
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    await act(async () => {
      root.render(
        createElement(MirrorRouteScreen, {
          route: {
            name: "Mirror",
            key: "mirror-resume",
            params: { selection: { macId: "mac-1", revision: "r1", intent: "screen" } },
          },
        } as never),
      );
    });
    await act(async () => {
      for (let index = 0; index < 4; index += 1) await Promise.resolve();
    });
    expect(state.stageProps).not.toBeNull();
    expect(state.consumeCalls).toBe(1);

    // A real background is still an end: the stage and its session retire,
    // while the consumed press stays for the return.
    state.texts = [];
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    expect(state.unmounts).toBe(1);
    expect(state.texts.join(" ")).not.toContain("Mirror isn’t available");

    // An iOS inactive is an interruption on the way back, not a blur: the
    // press stays claimed and nothing remounts yet.
    state.appState = "inactive";
    await act(async () => {
      for (const listener of state.appListeners) listener("inactive");
    });
    expect(state.mounts).toBe(1);

    // Coming back admits the press it already consumed: the stage returns
    // (and reconnects) instead of the unavailable panel. The first commit
    // after active, before any availability promise could flush, is clean.
    state.appState = "active";
    state.texts = [];
    act(() => {
      for (const listener of state.appListeners) listener("active");
    });
    const firstCommit = state.texts.join(" ");
    expect(firstCommit).not.toContain("Mirror isn’t available");
    expect(firstCommit).not.toContain("Open a saved Mac to start mirroring.");
    expect(state.consumeCalls).toBe(1);
    expect(state.mounts).toBe(2);
    expect(state.stageProps).not.toBeNull();

    // A navigation blur is not an iOS background: it forgets the press.
    state.texts = [];
    act(() => {
      for (const listener of state.navListeners["blur"] ?? []) listener();
    });
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.appState = "active";
  }
});

it("admits a press restored after process death without consuming it again", async () => {
  state.platform = "android";
  state.appState = "active";
  state.appListeners.clear();
  state.activityListeners.clear();
  state.navListeners = {};
  state.mirrorAvailable = true;
  state.stageProps = null;
  state.mounts = 0;
  state.unmounts = 0;
  state.consumeCalls = 0;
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

  try {
    const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
    await act(async () => {
      root.render(
        createElement(MirrorRouteScreen, {
          route: {
            name: "Mirror",
            key: "mirror-restored",
            params: {
              selection: { macId: "mac-1", revision: "r2", intent: "window" },
              resume: true,
            },
          },
        } as never),
      );
    });
    // The saved-state press was consumed by the process that died: the
    // restored route resumes it instead of asking for another one.
    expect(state.consumeCalls).toBe(0);
    expect(state.stageProps).not.toBeNull();
    expect(state.mounts).toBe(1);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
  }
});
