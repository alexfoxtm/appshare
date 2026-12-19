// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * The hardware back subscription contract: it exists only while the caller is
 * active, the screen is focused (route focus or sidebar) and the workspace tab
 * is active; it calls the newest callback without re-subscribing; and every
 * false state or unmount removes the listener it installed.
 */

import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, test, vi } from "vite-plus/test";

const harness = vi.hoisted(() => ({
  focused: true,
  paneRole: null as "sidebar" | "content" | "inspector" | null,
  tabActive: true,
  listeners: [] as Array<() => boolean>,
  subscriptions: [] as Array<{ remove: ReturnType<typeof vi.fn> }>,
  addEventListener: vi.fn(),
}));

vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => harness.focused,
}));

vi.mock("react-native", () => ({
  BackHandler: { addEventListener: harness.addEventListener },
}));

vi.mock("../components/ui/Pane", () => ({
  usePaneRole: () => harness.paneRole,
}));

vi.mock("../native/v5-workspace-context", async () => {
  const { createContext } = await import("react");
  return { NativeWorkspaceTabActivityContext: createContext(null) };
});

import { useHardwareBack } from "./backHandler";
import { NativeWorkspaceTabActivityContext } from "../native/v5-workspace-context";

type Props = {
  active: boolean;
  onBack: () => boolean;
};

function renderHardwareBack(initial: Props) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  let props = initial;
  let mounted = true;

  function Probe() {
    useHardwareBack(props.active, props.onBack);
    return null;
  }

  function tree() {
    return createElement(
      NativeWorkspaceTabActivityContext.Provider,
      { value: { active: harness.tabActive, isActive: () => harness.tabActive } },
      createElement(Probe),
    );
  }

  return {
    async mount() {
      await act(async () => root.render(tree()));
    },
    async update(next: Partial<Props>) {
      props = { ...props, ...next };
      await act(async () => root.render(tree()));
    },
    async rerender() {
      await act(async () => root.render(tree()));
    },
    async unmount() {
      if (!mounted) return;
      mounted = false;
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

beforeEach(() => {
  harness.focused = true;
  harness.paneRole = null;
  harness.tabActive = true;
  harness.listeners.length = 0;
  harness.subscriptions.length = 0;
  harness.addEventListener.mockReset();
  harness.addEventListener.mockImplementation((_event: string, listener: () => boolean) => {
    const subscription = { remove: vi.fn() };
    harness.listeners.push(listener);
    harness.subscriptions.push(subscription);
    return subscription;
  });
});

test.each([
  { active: true, focused: true, paneRole: null, tabActive: true, registered: 1 },
  { active: false, focused: true, paneRole: null, tabActive: true, registered: 0 },
  { active: true, focused: false, paneRole: null, tabActive: true, registered: 0 },
  { active: true, focused: false, paneRole: "sidebar", tabActive: true, registered: 1 },
  { active: true, focused: true, paneRole: null, tabActive: false, registered: 0 },
  { active: true, focused: false, paneRole: "sidebar", tabActive: false, registered: 0 },
  { active: false, focused: false, paneRole: "sidebar", tabActive: true, registered: 0 },
] as const)(
  "active $active, focused $focused, pane $paneRole, tab active $tabActive registers $registered",
  async ({ active, focused, paneRole, tabActive, registered }) => {
    harness.focused = focused;
    harness.paneRole = paneRole;
    harness.tabActive = tabActive;
    const screen = renderHardwareBack({ active, onBack: () => true });
    try {
      await screen.mount();
      expect(harness.addEventListener).toHaveBeenCalledTimes(registered);
      expect(harness.subscriptions).toHaveLength(registered);
    } finally {
      await screen.unmount();
    }
  },
);

test("the listener returns onBack's boolean", async () => {
  const onBack = vi.fn(() => false);
  const screen = renderHardwareBack({ active: true, onBack });
  try {
    await screen.mount();
    expect(harness.listeners[0]?.()).toBe(false);
    expect(onBack).toHaveBeenCalledTimes(1);

    onBack.mockReturnValue(true);
    expect(harness.listeners[0]?.()).toBe(true);
  } finally {
    await screen.unmount();
  }
});

test("a new onBack keeps the subscription and calls the newest callback", async () => {
  const first = vi.fn(() => true);
  const second = vi.fn(() => false);
  const screen = renderHardwareBack({ active: true, onBack: first });
  try {
    await screen.mount();
    const subscription = harness.subscriptions[0];
    const listener = harness.listeners[0];

    await screen.update({ onBack: second });

    expect(harness.addEventListener).toHaveBeenCalledTimes(1);
    expect(harness.subscriptions[0]).toBe(subscription);
    expect(harness.listeners[0]).toBe(listener);
    expect(listener?.()).toBe(false);
    expect(first).not.toHaveBeenCalled();
    expect(second).toHaveBeenCalledTimes(1);
  } finally {
    await screen.unmount();
  }
});

test("each gate flip removes the old subscription and adds one only for the true state", async () => {
  const screen = renderHardwareBack({ active: true, onBack: () => true });
  try {
    await screen.mount();
    expect(harness.subscriptions).toHaveLength(1);
    const first = harness.subscriptions[0];

    await screen.update({ active: false });
    expect(first?.remove).toHaveBeenCalledTimes(1);
    expect(harness.addEventListener).toHaveBeenCalledTimes(1);

    await screen.update({ active: true });
    expect(harness.addEventListener).toHaveBeenCalledTimes(2);
    const second = harness.subscriptions[1];

    harness.focused = false;
    await screen.rerender();
    expect(second?.remove).toHaveBeenCalledTimes(1);
    expect(harness.addEventListener).toHaveBeenCalledTimes(2);

    harness.focused = true;
    await screen.rerender();
    expect(harness.addEventListener).toHaveBeenCalledTimes(3);
    const third = harness.subscriptions[2];

    harness.tabActive = false;
    await screen.rerender();
    expect(third?.remove).toHaveBeenCalledTimes(1);
    expect(harness.addEventListener).toHaveBeenCalledTimes(3);

    harness.tabActive = true;
    await screen.rerender();
    expect(harness.addEventListener).toHaveBeenCalledTimes(4);
    const fourth = harness.subscriptions[3];

    await screen.unmount();
    expect(fourth?.remove).toHaveBeenCalledTimes(1);
  } finally {
    await screen.unmount();
  }
});
