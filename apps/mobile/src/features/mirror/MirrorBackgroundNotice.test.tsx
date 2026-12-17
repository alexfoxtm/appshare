// @vitest-environment jsdom

/**
 * The pre-background notice's UI: it follows the app state the route sees,
 * warns only for a live share between `inactive` and the background, and
 * clears the moment the app is active again.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { current: "active" as string };
  return {
    state,
    listeners,
    emit(next: string) {
      state.current = next;
      for (const listener of [...listeners]) listener();
    },
    addEventListener(_event: string, listener: () => void) {
      listeners.add(listener);
      return { remove: () => listeners.delete(listener) };
    },
  };
});

vi.mock("react-native", () => ({
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  AppState: {
    get currentState() {
      return native.state.current;
    },
    addEventListener: native.addEventListener,
  },
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityLiveRegion,
  }: {
    children: ReactNode;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
  }) => <span aria-live={accessibilityLiveRegion}>{children}</span>,
}));

import { MirrorBackgroundNotice } from "./MirrorBackgroundNotice";

const NOTE = "Sharing stops when AppShare goes to the background.";

function setup() {
  native.state.current = "active";
  native.listeners.clear();
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  return {
    text: () => container.textContent,
    async render(sharing: boolean) {
      await act(async () => root.render(<MirrorBackgroundNotice sharing={sharing} />));
    },
    async appState(next: string) {
      await act(async () => native.emit(next));
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("warns between a live share and the background, then clears on return", async () => {
  const ui = setup();
  try {
    await ui.render(true);
    expect(ui.text()).toBe("");
    await ui.appState("inactive");
    expect(ui.text()).toBe(NOTE);
    // A foreground interruption alone keeps the session: the note is a
    // warning, and it leaves as soon as the app is active again.
    await ui.appState("active");
    expect(ui.text()).toBe("");
    // The real background retires the share; the note does not linger.
    await ui.appState("inactive");
    await ui.appState("background");
    expect(ui.text()).toBe("");
  } finally {
    await ui.dispose();
  }
});

it("never warns without a live share", async () => {
  const ui = setup();
  try {
    await ui.render(false);
    await ui.appState("inactive");
    expect(ui.text()).toBe("");
  } finally {
    await ui.dispose();
  }
});
