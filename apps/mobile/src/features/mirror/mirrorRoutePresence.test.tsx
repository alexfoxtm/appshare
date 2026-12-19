/**
 * The route's app-state wiring: one foreground interruption keeps the Mirror
 * stage (and so its authorized session) mounted. On iOS a real background or a
 * navigation blur retires it; on Android a pause keeps it until the Activity
 * stop.
 */

import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { MirrorRouteInactive } from "./mirrorPresence";

const state = vi.hoisted(() => ({
  appState: "active" as string,
  platform: "ios" as string,
  focused: true,
  appListeners: new Set<(state: string) => void>(),
  activityListeners: new Set<() => void>(),
  navListeners: {} as Record<string, Set<() => void>>,
  mirrorAvailable: true,
  stageProps: null as null | {
    active: boolean;
    foreground: boolean;
    resuming?: boolean;
    subscribeToRouteInactive: (retire: (reason: MirrorRouteInactive) => void) => () => void;
  },
  mounts: 0,
  unmounts: 0,
  consumeCalls: 0,
  consumeRefused: false,
  availableCalls: 0,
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
  useIsFocused: () => state.focused,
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
  isHomeMirrorAvailable: async () => {
    state.availableCalls += 1;
    return state.mirrorAvailable;
  },
}));
vi.mock("../connection/savedMacs", () => ({
  consumeView: () => {
    state.consumeCalls += 1;
    return !state.consumeRefused;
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

    // A background is not an end until it outlives the posture grace: a fold
    // can report one for a moment while the scene is handed over.
    state.appState = "background";
    vi.useFakeTimers();
    try {
      await act(async () => {
        for (const listener of state.appListeners) listener("background");
      });
      expect(retire).not.toHaveBeenCalled();
      expect(state.unmounts).toBe(0);

      // Still backgrounded past the grace: the route un-admits and the stage
      // (with its authorized session) unmounts.
      await act(async () => {
        vi.advanceTimersByTime(1_500);
      });
      expect(state.unmounts).toBe(1);
    } finally {
      vi.useRealTimers();
    }

    // A navigation blur ends it too, whatever the app state.
    for (const listener of state.navListeners["blur"] ?? []) listener();
    expect(retire).toHaveBeenCalledOnce();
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

    // The Activity stop is Android's real background: the stage (with its
    // authorized session) unmounts, but the press stays for the return.
    await act(async () => {
      for (const listener of state.activityListeners) listener();
    });
    expect(retire).toHaveBeenCalledOnce();
    expect(state.unmounts).toBe(1);
    expect(state.consumeCalls).toBe(1);

    // Back in front: the kept press is admitted again as a resume, not a new
    // press, so the stage returns instead of the unavailable panel.
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.mounts).toBe(2);
    // The stage props read through the harness's null-narrowed type.
    expect((state.stageProps as { resuming?: boolean } | null)?.resuming).toBe(true);
    expect(state.consumeCalls).toBe(1);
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

    // A background that outlives the posture grace is still an end: the
    // stage and its session retire, while the consumed press stays for the
    // return.
    state.texts = [];
    state.appState = "background";
    vi.useFakeTimers();
    try {
      await act(async () => {
        for (const listener of state.appListeners) listener("background");
      });
      await act(async () => {
        vi.advanceTimersByTime(1_500);
      });
    } finally {
      vi.useRealTimers();
    }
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

it("keeps the stage and the press through a background that is a posture handoff", async () => {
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
            key: "mirror-fold",
            params: { selection: { macId: "mac-1", revision: "r1", intent: "screen" } },
          },
        } as never),
      );
    });
    await act(async () => {
      for (let index = 0; index < 4; index += 1) await Promise.resolve();
    });
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
    const retire = vi.fn();
    state.stageProps!.subscribeToRouteInactive(retire);

    // A fold hands the scene over and reports background for a moment. The
    // stage stays mounted with the same press: no reconnect, no new press.
    vi.useFakeTimers();
    try {
      state.appState = "background";
      await act(async () => {
        for (const listener of state.appListeners) listener("background");
      });
      // While the background is pending it is an interruption: no controls,
      // but the stage and its session stay on screen and mounted.
      expect(state.stageProps?.active).toBe(false);
      expect(state.stageProps?.foreground).toBe(true);
      expect(state.unmounts).toBe(0);
      expect(retire).not.toHaveBeenCalled();
      // The app is back before the posture grace: nothing retires.
      state.appState = "active";
      await act(async () => {
        for (const listener of state.appListeners) listener("active");
      });
      await act(async () => {
        vi.advanceTimersByTime(5_000);
      });
    } finally {
      vi.useRealTimers();
    }
    expect(state.unmounts).toBe(0);
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
    const stage = state.stageProps as { active: boolean; foreground: boolean } | null;
    expect(stage?.foreground).toBe(true);
    expect(stage?.active).toBe(true);

    // A background that outlives the grace while the process is frozen still
    // leaves: the clock is compared on the way back, not only by the timer.
    vi.useFakeTimers();
    try {
      state.appState = "background";
      await act(async () => {
        for (const listener of state.appListeners) listener("background");
      });
      // Ten seconds pass with no timer running, as when the process was
      // suspended: the pending grace timer never fired.
      vi.setSystemTime(Date.now() + 10_000);
      state.appState = "active";
      await act(async () => {
        for (const listener of state.appListeners) listener("active");
      });
    } finally {
      vi.useRealTimers();
    }
    expect(state.unmounts).toBe(1);
    expect(state.mounts).toBe(2);
    expect((state.stageProps as { resuming?: boolean } | null)?.resuming).toBe(true);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.appState = "active";
  }
});

function resetRoute(platform: "ios" | "android") {
  state.platform = platform;
  state.appState = "active";
  state.focused = true;
  state.appListeners.clear();
  state.activityListeners.clear();
  state.navListeners = {};
  state.mirrorAvailable = true;
  state.stageProps = null;
  state.mounts = 0;
  state.unmounts = 0;
  state.consumeCalls = 0;
  state.consumeRefused = false;
  state.availableCalls = 0;
  state.texts = [];
  state.buttons = [];
  state.goBack.mockClear();
}

async function mountRoute(
  key: string,
  selection: { macId: string; revision: string } | null = { macId: "mac-1", revision: "r1" },
) {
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
  const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
  await act(async () => {
    root.render(
      createElement(MirrorRouteScreen, {
        route: {
          name: "Mirror",
          key,
          params: selection === null ? {} : { selection },
        },
      } as never),
    );
  });
  return root;
}

it("keeps an Android Activity stop through a later pause and names the stop", async () => {
  resetRoute("android");
  const root = await mountRoute("mirror-android-stop-active");
  try {
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
    const retire = vi.fn();
    state.stageProps!.subscribeToRouteInactive(retire);

    // Home can stop the Activity while AppState still reads active. The stop
    // retires the stage and is reported as such, not as a blur.
    await act(async () => {
      for (const listener of state.activityListeners) listener();
    });
    expect(retire).toHaveBeenCalledExactlyOnceWith("stopped");
    expect(state.unmounts).toBe(1);
    expect(state.consumeCalls).toBe(1);

    // A later pause is not a return: the kept press waits for active.
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    expect(state.mounts).toBe(1);
    expect(state.unmounts).toBe(1);
    expect(state.texts.join(" ")).not.toContain("Mirror isn’t available");

    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.mounts).toBe(2);
    expect((state.stageProps as { resuming?: boolean } | null)?.resuming).toBe(true);
    expect(state.consumeCalls).toBe(1);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
  }
});

it("does not resume an Android stopped press after a navigation blur forgets it", async () => {
  resetRoute("android");
  const root = await mountRoute("mirror-android-stop-blur");
  try {
    const retire = vi.fn();
    state.stageProps!.subscribeToRouteInactive(retire);

    await act(async () => {
      for (const listener of state.activityListeners) listener();
    });
    expect(state.unmounts).toBe(1);

    // A navigation blur still owns the press, even after a stop: it forgets
    // the press and shows the unavailable panel instead of keeping it.
    state.texts = [];
    act(() => {
      for (const listener of state.navListeners["blur"] ?? []) listener();
    });
    expect(retire.mock.calls).toEqual([["stopped"], ["blur"]]);
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");

    // Returning to active reaches the stopped-return guard with the press
    // gone: nothing remounts and nothing is consumed again.
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
  }
});

it("does not resume an Android stopped press after the route loses focus", async () => {
  resetRoute("android");
  const root = await mountRoute("mirror-android-stop-focus");
  try {
    await act(async () => {
      for (const listener of state.activityListeners) listener();
    });
    expect(state.unmounts).toBe(1);

    // Losing focus without a blur event still blocks the return: only a
    // focused route that kept its press resumes.
    state.focused = false;
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
    state.focused = true;
  }
});

it.each(["timer", "frozen"] as const)(
  "resumes an iOS background press without re-asking availability (%s)",
  async (settle) => {
    resetRoute("ios");
    const root = await mountRoute(`mirror-ios-resume-no-reask-${settle}`);
    try {
      expect(state.mounts).toBe(1);
      expect(state.consumeCalls).toBe(1);
      expect(state.availableCalls).toBe(1);
      // A capability read that is no longer available must not revoke the
      // press the route already consumed: resume skips that read entirely.
      state.mirrorAvailable = false;
      state.texts = [];
      vi.useFakeTimers();
      try {
        state.appState = "background";
        await act(async () => {
          for (const listener of state.appListeners) listener("background");
        });
        if (settle === "timer") {
          await act(async () => {
            vi.advanceTimersByTime(1_500);
          });
          expect(state.unmounts).toBe(1);
          vi.useRealTimers();
        } else {
          vi.setSystemTime(Date.now() + 10_000);
        }
        state.appState = "active";
        await act(async () => {
          for (const listener of state.appListeners) listener("active");
        });
      } finally {
        vi.useRealTimers();
      }
      await act(async () => {
        for (let index = 0; index < 4; index += 1) await Promise.resolve();
      });
      expect(state.availableCalls).toBe(1);
      expect(state.consumeCalls).toBe(1);
      expect(state.mounts).toBe(2);
      expect(state.unmounts).toBe(1);
      expect(state.stageProps).not.toBeNull();
      expect((state.stageProps as { resuming?: boolean } | null)?.resuming).toBe(true);
      expect(state.texts.join(" ")).not.toContain("Mirror isn’t available");
    } finally {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
      state.appState = "active";
      state.mirrorAvailable = true;
    }
  },
);

it("forgets the consumed press when the route loses focus", async () => {
  resetRoute("ios");
  const root = await mountRoute("mirror-focus-lost");
  try {
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(1);
    expect(state.availableCalls).toBe(1);
    // The press was consumed once; it is no longer available to consume again.
    state.consumeRefused = true;
    state.focused = false;
    state.appState = "inactive";
    await act(async () => {
      for (const listener of state.appListeners) listener("inactive");
    });
    expect(state.unmounts).toBe(1);
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");

    // Regaining focus does not resume the forgotten press: it must consume a
    // fresh press, and the refused one stays unavailable.
    state.texts = [];
    state.focused = true;
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    await act(async () => {
      for (let index = 0; index < 4; index += 1) await Promise.resolve();
    });
    expect(state.mounts).toBe(1);
    expect(state.consumeCalls).toBe(2);
    expect(state.availableCalls).toBe(1);
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
    state.focused = true;
    state.consumeRefused = false;
    state.appState = "active";
  }
});

it("shows unavailable when a saved-Mac press is refused and never claims it", async () => {
  resetRoute("ios");
  state.consumeRefused = true;
  const root = await mountRoute("mirror-consume-refused");
  try {
    expect(state.consumeCalls).toBe(1);
    expect(state.availableCalls).toBe(0);
    expect(state.mounts).toBe(0);
    expect(state.stageProps).toBeNull();
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");

    // A background return is not a resume of a press the route refused: it
    // tries to consume again and stays on the unavailable panel.
    state.texts = [];
    state.appState = "background";
    await act(async () => {
      for (const listener of state.appListeners) listener("background");
    });
    state.appState = "active";
    await act(async () => {
      for (const listener of state.appListeners) listener("active");
    });
    await act(async () => {
      for (let index = 0; index < 4; index += 1) await Promise.resolve();
    });
    expect(state.mounts).toBe(0);
    expect(state.stageProps).toBeNull();
    expect(state.consumeCalls).toBe(2);
    expect(state.availableCalls).toBe(0);
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
    state.consumeRefused = false;
    state.appState = "active";
  }
});

it("shows unavailable for a route with no press without consuming or asking", async () => {
  resetRoute("ios");
  const root = await mountRoute("mirror-no-selection", null);
  try {
    expect(state.consumeCalls).toBe(0);
    expect(state.availableCalls).toBe(0);
    expect(state.mounts).toBe(0);
    expect(state.stageProps).toBeNull();
    expect(state.texts.join(" ")).toContain("Mirror isn’t available");
  } finally {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    state.platform = "ios";
    state.appState = "active";
  }
});
