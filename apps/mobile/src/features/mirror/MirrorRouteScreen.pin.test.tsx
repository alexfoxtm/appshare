/**
 * Screen-level regression pin for the Mirror route's stable frame, independent of the mirror
 * session: title and primary rows of the checking and unavailable states, one primary action
 * (Back) per state, Back disabled but never removed while the capability read pends, the a11y
 * roles of status/reason/action, and no centered-modal trap. Details are in the test names.
 */

import { act, createElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const state = vi.hoisted(() => ({
  mirrorAvailable: null as Promise<boolean> | null,
  resolveMirror: null as ((available: boolean) => void) | null,
  rejectMirror: null as ((error: unknown) => void) | null,
  availableCalls: 0,
  pending: null as { macId: string; revision: string; press?: number } | null,
  consumeCalls: 0,
  stageMounts: 0,
  canGoBack: true,
  appState: "active",
  appListeners: new Set<(state: string) => void>(),
  blurListeners: new Set<() => void>(),
  goBack: vi.fn(),
  navigate: vi.fn(),
}));

vi.mock("@react-navigation/native", () => {
  // One navigation object for the screen's life, as the real hook returns:
  // a fresh object per render would re-run every effect keyed on it.
  const navigation = {
    isFocused: () => true,
    canGoBack: () => state.canGoBack,
    goBack: state.goBack,
    navigate: state.navigate,
    addListener: (event: string, listener: () => void) => {
      if (event === "blur") state.blurListeners.add(listener);
      return () => {
        if (event === "blur") state.blurListeners.delete(listener);
      };
    },
  };
  return { useIsFocused: () => true, useNavigation: () => navigation };
});

vi.mock("react-native", () => ({
  View: ({
    children,
    className,
    accessibilityViewIsModal,
  }: {
    children?: ReactNode;
    className?: string;
    accessibilityViewIsModal?: boolean;
  }) => (
    <div data-class={className} data-view-is-modal={accessibilityViewIsModal ? "true" : undefined}>
      {children}
    </div>
  ),
  ActivityIndicator: () => <i data-indicator />,
  Platform: { OS: "ios" },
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
  getAppShareMirror: () => ({ addListener: () => ({ remove: () => {} }) }),
  isHomeMirrorAvailable: () => {
    state.availableCalls += 1;
    return state.mirrorAvailable;
  },
}));
vi.mock("../connection/savedMacs", () => ({
  consumeView: (candidate: { macId: string; revision: string; press?: number }) => {
    state.consumeCalls += 1;
    if (state.pending !== candidate) return false;
    state.pending = null;
    return true;
  },
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    accessibilityLiveRegion,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "polite" | "assertive";
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    onPress,
    disabled,
    loading,
  }: {
    label: string;
    onPress: () => void;
    disabled?: boolean;
    loading?: boolean;
  }) => (
    <button
      aria-label={label}
      aria-busy={loading || undefined}
      disabled={disabled || loading}
      onClick={disabled || loading ? undefined : onPress}
    >
      {label}
    </button>
  ),
}));
vi.mock("./MirrorStage", () => ({
  MirrorStage: () => {
    state.stageMounts += 1;
    return <div data-stage />;
  },
}));

function reset() {
  state.mirrorAvailable = null;
  state.resolveMirror = null;
  state.rejectMirror = null;
  state.availableCalls = 0;
  state.pending = null;
  state.consumeCalls = 0;
  state.stageMounts = 0;
  state.canGoBack = true;
  state.appState = "active";
  state.appListeners.clear();
  state.blurListeners.clear();
  state.goBack.mockReset();
  state.navigate.mockReset();
}

const selection = { macId: "mac-1", revision: "r1" };

function mountWith(
  Component: typeof import("./MirrorRouteScreen").MirrorRouteScreen,
  routeSelection: typeof selection,
) {
  return createElement(Component, {
    route: { name: "Mirror", key: "mirror-pin", params: { selection: routeSelection } },
  } as never);
}

async function mount() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  const { MirrorRouteScreen } = await import("./MirrorRouteScreen");
  await act(async () => {
    root.render(mountWith(MirrorRouteScreen, selection));
  });
  return {
    container,
    buttons: () => [...container.querySelectorAll("button")],
    button: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    text: () => container.textContent ?? "",
    rerender: (next: typeof selection) =>
      act(async () => root.render(mountWith(MirrorRouteScreen, next))),
    dispose: () => act(async () => root.unmount()),
  };
}

function captureUnhandled() {
  const unhandled: unknown[] = [];
  const onUnhandled = (reason: unknown) => {
    unhandled.push(reason);
  };
  process.on("unhandledRejection", onUnhandled);
  return {
    unhandled,
    stop: () => process.off("unhandledRejection", onUnhandled),
  };
}

async function flushRejection() {
  await act(async () => {
    await Promise.resolve();
    await new Promise((resolve) => setImmediate(resolve));
  });
}

it("states the pending read as a polite status with one enabled exit and no trap", async () => {
  reset();
  state.pending = selection;
  state.mirrorAvailable = new Promise((resolve) => {
    state.resolveMirror = resolve;
  });
  const ui = await mount();
  try {
    // Title/rows: the pending state names itself and nothing else claims to be ready.
    expect(ui.text()).toContain("Checking Mirror availability");
    expect(ui.container.querySelector('[aria-live="polite"]')!.textContent).toBe(
      "Checking Mirror availability",
    );
    // One action per state, and it is the exit: enabled while loading.
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual(["Back"]);
    const back = ui.button("Back")!;
    expect(back.disabled).toBe(false);
    expect(back.getAttribute("aria-busy")).toBeNull();
    // No centered-modal trap: no dialog surface, no modal view, and the stage
    // is not up yet.
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
    expect(ui.container.querySelector('[aria-modal="true"]')).toBeNull();
    expect(ui.container.querySelector('[data-view-is-modal="true"]')).toBeNull();
    expect(state.stageMounts).toBe(0);

    // The read settles unavailable: a header reason, the same single exit.
    await act(async () => state.resolveMirror!(false));
    expect(ui.text()).toContain("Mirror isn’t available");
    expect(ui.text()).toContain("Open a saved Mac to start mirroring.");
    expect(ui.container.querySelector('[role="header"]')!.textContent).toBe(
      "Mirror isn’t available",
    );
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual(["Back"]);
    expect(ui.button("Back")!.disabled).toBe(false);
    expect(state.stageMounts).toBe(0);
  } finally {
    await ui.dispose();
  }
});

it("opens Connections when Back has no history to pop", async () => {
  reset();
  // No selection can be admitted: the fallback is up synchronously.
  state.pending = null;
  state.canGoBack = false;
  const ui = await mount();
  try {
    act(() => ui.button("Back")!.click());
    expect(state.navigate).toHaveBeenCalledExactlyOnceWith("Connections");
    expect(state.goBack).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});

it("shows the unavailable panel when the availability ask rejects, with no unhandled rejection", async () => {
  reset();
  state.pending = selection;
  state.mirrorAvailable = new Promise((_resolve, reject) => {
    state.rejectMirror = reject;
  });
  const unhandled = captureUnhandled();
  const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  const ui = await mount();
  try {
    expect(ui.text()).toContain("Checking Mirror availability");
    await act(async () => {
      state.rejectMirror!(new Error("bridge missing"));
    });
    await flushRejection();
    // The rejection is handled and logged, never leaked.
    expect(unhandled.unhandled).toEqual([]);
    expect(warn).toHaveBeenCalledOnce();
    // The existing unavailable panel and its Back exit replace Starting.
    expect(ui.text()).toContain("Mirror isn’t available");
    expect(ui.text()).toContain("Open a saved Mac to start mirroring.");
    expect(ui.container.querySelector('[role="header"]')!.textContent).toBe(
      "Mirror isn’t available",
    );
    expect(ui.buttons().map((button) => button.getAttribute("aria-label"))).toEqual(["Back"]);
    expect(ui.button("Back")!.disabled).toBe(false);
    expect(state.stageMounts).toBe(0);
  } finally {
    warn.mockRestore();
    unhandled.stop();
    await ui.dispose();
  }
});

it("releases the press after a rejected ask so a fresh press retries", async () => {
  reset();
  state.pending = selection;
  state.mirrorAvailable = new Promise((_resolve, reject) => {
    state.rejectMirror = reject;
  });
  const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  const ui = await mount();
  try {
    await act(async () => {
      state.rejectMirror!(new Error("bridge missing"));
    });
    await flushRejection();
    expect(state.availableCalls).toBe(1);
    expect(state.consumeCalls).toBe(1);

    // A background/foreground return must not treat the failed press as a
    // resume: the panel stays and the stage never mounts.
    state.appState = "background";
    act(() => {
      for (const listener of state.appListeners) listener("background");
    });
    state.appState = "active";
    act(() => {
      for (const listener of state.appListeners) listener("active");
    });
    expect(state.stageMounts).toBe(0);
    expect(ui.text()).toContain("Mirror isn’t available");

    // Leave the route, then press the same Mac again: a new press must ask
    // availability again instead of inheriting the failed claim.
    act(() => {
      for (const listener of state.blurListeners) listener();
    });
    const consumedBeforePress = state.consumeCalls;
    const nextPress = { macId: "mac-1", revision: "r1", press: 2 };
    state.pending = nextPress;
    state.mirrorAvailable = new Promise((resolve) => {
      state.resolveMirror = resolve;
    });
    await ui.rerender(nextPress);
    expect(state.availableCalls).toBe(2);
    expect(state.consumeCalls).toBe(consumedBeforePress + 1);
    await act(async () => state.resolveMirror!(true));
    expect(state.stageMounts).toBe(1);
  } finally {
    warn.mockRestore();
    await ui.dispose();
  }
});

it("ignores a rejection that lands after blur or unmount", async () => {
  reset();
  state.pending = selection;
  state.mirrorAvailable = new Promise((_resolve, reject) => {
    state.rejectMirror = reject;
  });
  const unhandled = captureUnhandled();
  const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  const ui = await mount();
  try {
    // Blur before the ask settles: the panel is already up and the rejection
    // must not log or change the state.
    act(() => {
      for (const listener of state.blurListeners) listener();
    });
    expect(ui.text()).toContain("Mirror isn’t available");
    await act(async () => {
      state.rejectMirror!(new Error("bridge missing after blur"));
    });
    await flushRejection();
    expect(warn).not.toHaveBeenCalled();
    expect(unhandled.unhandled).toEqual([]);
    expect(ui.text()).toContain("Mirror isn’t available");
    expect(state.stageMounts).toBe(0);
  } finally {
    unhandled.stop();
    await ui.dispose();
    warn.mockRestore();
  }

  // A rejection delivered after unmount is quiet too.
  reset();
  state.pending = selection;
  state.mirrorAvailable = new Promise((_resolve, reject) => {
    state.rejectMirror = reject;
  });
  const unhandledAfterUnmount = captureUnhandled();
  const warnAfterUnmount = vi.spyOn(console, "warn").mockImplementation(() => {});
  const second = await mount();
  await second.dispose();
  try {
    await act(async () => {
      state.rejectMirror!(new Error("bridge missing after unmount"));
    });
    await flushRejection();
    expect(warnAfterUnmount).not.toHaveBeenCalled();
    expect(unhandledAfterUnmount.unhandled).toEqual([]);
    expect(second.container.innerHTML).toBe("");
  } finally {
    warnAfterUnmount.mockRestore();
    unhandledAfterUnmount.stop();
  }
});
