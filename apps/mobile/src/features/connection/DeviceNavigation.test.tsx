/**
 * The Duo home tabs: the system tab bar in every pose. UIKit's tab sidebar moves the
 * bar to a leading iPad-style column, so the Duo never asks for it.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  View: ({ children, style }: { children?: ReactNode; style?: object }) => (
    <div style={style}>{children}</div>
  ),
  Pressable: ({
    children,
    accessibilityLabel,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    onPress?: () => void;
  }) => (
    <button aria-label={accessibilityLabel} onClick={onPress}>
      {children}
    </button>
  ),
  StyleSheet: { hairlineWidth: 1 },
}));
vi.mock("react-native-screens", () => ({
  Tabs: {
    Host: ({ ios, children }: { ios?: unknown; children?: ReactNode }) => (
      <div data-testid="tabs-host" data-ios={JSON.stringify(ios ?? null)}>
        {children}
      </div>
    ),
    Screen: ({
      title,
      ios,
      children,
    }: {
      title?: string;
      ios?: { icon?: { name?: string } };
      children?: ReactNode;
    }) => (
      <section data-title={title} data-icon={ios?.icon?.name}>
        {children}
      </section>
    ),
  },
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { ConnectionsSystemTabs } from "./DeviceNavigation";

afterEach(() => {
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  await act(async () => root.render(node));
  return {
    container,
    dispose: () =>
      act(async () => {
        root.unmount();
        container.remove();
      }),
  };
}

test("the Duo home tabs keep the plain system tab bar, never the iPad sidebar", async () => {
  const view = await render(
    <ConnectionsSystemTabs tab="devices" onChange={() => {}}>
      <p>the list</p>
    </ConnectionsSystemTabs>,
  );
  try {
    const host = view.container.querySelector<HTMLElement>('[data-testid="tabs-host"]')!;
    // The vertical Duo bar stays on the trailing edge with the standard
    // selection; asking for tabSidebar moved it to a leading sidebar.
    expect(host.getAttribute("data-ios")).toBe("null");
    const screens = [...view.container.querySelectorAll<HTMLElement>("section[data-title]")];
    expect(screens.map((screen) => screen.getAttribute("data-title"))).toEqual([
      "Favorites",
      "Devices",
      "Windows",
    ]);
    expect(screens.map((screen) => screen.getAttribute("data-icon"))).toEqual([
      "star",
      "desktopcomputer",
      "macwindow",
    ]);
    // Only the selected tab draws the shared list.
    expect(screens[1]!.textContent).toBe("the list");
    expect(screens[0]!.textContent).toBe("");
    expect(screens[2]!.textContent).toBe("");
  } finally {
    await view.dispose();
  }
});
