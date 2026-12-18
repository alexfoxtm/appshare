/**
 * The Duo home tabs: the system tab bar in every pose, and the system tab
 * sidebar where the bar stands vertically and UIKit would drop the labels.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  verticalBarEdge: "right" as "none" | "left" | "right",
}));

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
    Host: ({
      ios,
      children,
    }: {
      ios?: {
        tabBarControllerMode?: string;
        tabBarSidebarPreferredPlacement?: string;
      };
      children?: ReactNode;
    }) => (
      <div
        data-testid="tabs-host"
        data-mode={ios?.tabBarControllerMode}
        data-placement={ios?.tabBarSidebarPreferredPlacement}
      >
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
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({
    hasHinge: true,
    width: 951,
    height: 669,
    horizontalSizeClass: "regular",
    verticalSizeClass: "regular",
    verticalBarEdge: env.verticalBarEdge,
    safeArea: { top: 0, bottom: 0, left: 0, right: 86 },
    reservedRegions: [],
  }),
}));

import { ConnectionsSystemTabs } from "./DeviceNavigation";

afterEach(() => {
  env.verticalBarEdge = "right";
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

test("the vertical Duo bar asks for the labeled system sidebar", async () => {
  const view = await render(
    <ConnectionsSystemTabs tab="devices" onChange={() => {}}>
      <p>the list</p>
    </ConnectionsSystemTabs>,
  );
  try {
    const host = view.container.querySelector<HTMLElement>('[data-testid="tabs-host"]')!;
    expect(host.getAttribute("data-mode")).toBe("tabSidebar");
    expect(host.getAttribute("data-placement")).toBe("sidebar");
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

test("a horizontal bar keeps the ordinary system tab bar", async () => {
  env.verticalBarEdge = "none";
  const view = await render(
    <ConnectionsSystemTabs tab="favorites" onChange={() => {}}>
      <p>the list</p>
    </ConnectionsSystemTabs>,
  );
  try {
    const host = view.container.querySelector<HTMLElement>('[data-testid="tabs-host"]')!;
    expect(host.getAttribute("data-mode")).toBeNull();
    expect(host.getAttribute("data-placement")).toBeNull();
    expect(view.container.querySelector('[data-title="Favorites"]')?.textContent).toBe("the list");
  } finally {
    await view.dispose();
  }
});
