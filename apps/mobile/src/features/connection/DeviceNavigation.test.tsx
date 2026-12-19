/**
 * The Duo home tabs: the system tab bar in every pose. UIKit's tab sidebar moves the
 * bar to a leading iPad-style column, so the Duo never asks for it.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => {
  const defaultMetrics = {
    hasHinge: true,
    width: 951,
    height: 669,
    horizontalSizeClass: "regular",
    verticalSizeClass: "regular",
    verticalBarEdge: "right" as "none" | "left" | "right",
    safeArea: { top: 0, bottom: 0, left: 0, right: 86 },
    reservedRegions: [],
  };
  return {
    defaultMetrics,
    metrics: defaultMetrics as typeof defaultMetrics | null,
    selection: { selectedScreenKey: "devices", provenance: 1 },
  };
});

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
      navStateRequest,
      onTabSelected,
      children,
    }: {
      ios?: unknown;
      navStateRequest?: {
        readonly selectedScreenKey?: string;
        readonly baseProvenance?: number;
      };
      onTabSelected?: (event: {
        readonly nativeEvent: { readonly selectedScreenKey: string; readonly provenance: number };
      }) => void;
      children?: ReactNode;
    }) => (
      <div
        data-testid="tabs-host"
        data-ios={JSON.stringify(ios ?? null)}
        data-selected={navStateRequest?.selectedScreenKey}
        data-provenance={navStateRequest?.baseProvenance}
      >
        <button
          data-testid="select-tab"
          onClick={() => onTabSelected?.({ nativeEvent: env.selection })}
        />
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
  useNativeLayoutMetrics: () => env.metrics,
}));

import { ConnectionsSystemTabs, type ConnectionsTab } from "./DeviceNavigation";

afterEach(() => {
  env.metrics = env.defaultMetrics;
  env.selection = { selectedScreenKey: "devices", provenance: 1 };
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

const postureCases: ReadonlyArray<{
  readonly name: string;
  readonly metrics: (typeof env)["defaultMetrics"] | null;
}> = [
  {
    name: "a trailing vertical bar",
    metrics: { ...env.defaultMetrics, verticalBarEdge: "right" },
  },
  {
    name: "a leading vertical bar",
    metrics: { ...env.defaultMetrics, verticalBarEdge: "left" },
  },
  {
    name: "a horizontal bar",
    metrics: { ...env.defaultMetrics, verticalBarEdge: "none" },
  },
  {
    name: "missing layout metrics",
    metrics: null,
  },
];

test.each(postureCases)(
  "$name still asks for no tab controller mode or placement",
  async (entry) => {
    env.metrics = entry.metrics;
    const view = await render(
      <ConnectionsSystemTabs tab="devices" onChange={() => {}}>
        <p>the list</p>
      </ConnectionsSystemTabs>,
    );
    try {
      const host = view.container.querySelector<HTMLElement>('[data-testid="tabs-host"]')!;
      expect(host.getAttribute("data-ios")).toBe("null");
      expect(host.getAttribute("data-selected")).toBe("devices");
      expect(host.getAttribute("data-provenance")).toBe("0");
    } finally {
      await view.dispose();
    }
  },
);

const selectedTabCases: ReadonlyArray<{
  readonly tab: ConnectionsTab;
  readonly title: string;
}> = [
  { tab: "favorites", title: "Favorites" },
  { tab: "devices", title: "Devices" },
  { tab: "windows", title: "Windows" },
];

test.each(selectedTabCases)(
  "tab $tab draws the shared list only in its own screen",
  async (entry) => {
    const view = await render(
      <ConnectionsSystemTabs tab={entry.tab} onChange={() => {}}>
        <p>the list</p>
      </ConnectionsSystemTabs>,
    );
    try {
      const screens = [...view.container.querySelectorAll<HTMLElement>("section[data-title]")];
      expect(
        screens
          .filter((screen) => screen.textContent === "the list")
          .map((screen) => screen.getAttribute("data-title")),
      ).toEqual([entry.title]);
      expect(
        view.container
          .querySelector<HTMLElement>('[data-testid="tabs-host"]')!
          .getAttribute("data-selected"),
      ).toBe(entry.tab);
    } finally {
      await view.dispose();
    }
  },
);

const selectionCases: ReadonlyArray<{
  readonly name: string;
  readonly currentTab: ConnectionsTab;
  readonly selection: { readonly selectedScreenKey: string; readonly provenance: number };
  readonly expectedChange: ConnectionsTab | null;
}> = [
  {
    name: "a different tab is handed to onChange",
    currentTab: "devices",
    selection: { selectedScreenKey: "windows", provenance: 4 },
    expectedChange: "windows",
  },
  {
    name: "the current tab does not call onChange",
    currentTab: "devices",
    selection: { selectedScreenKey: "devices", provenance: 5 },
    expectedChange: null,
  },
  {
    name: "an unknown screen key is ignored",
    currentTab: "favorites",
    selection: { selectedScreenKey: "settings", provenance: 6 },
    expectedChange: null,
  },
];

test.each(selectionCases)("native selection: $name", async (entry) => {
  env.selection = entry.selection;
  const onChange = vi.fn();
  const view = await render(
    <ConnectionsSystemTabs tab={entry.currentTab} onChange={onChange}>
      <p>the list</p>
    </ConnectionsSystemTabs>,
  );
  try {
    const select = view.container.querySelector<HTMLButtonElement>('[data-testid="select-tab"]')!;
    await act(async () => select.click());
    const host = view.container.querySelector<HTMLElement>('[data-testid="tabs-host"]')!;
    expect(host.getAttribute("data-provenance")).toBe(String(entry.selection.provenance));
    if (entry.expectedChange === null) {
      expect(onChange).not.toHaveBeenCalled();
    } else {
      expect(onChange).toHaveBeenCalledTimes(1);
      expect(onChange).toHaveBeenCalledWith(entry.expectedChange);
    }
  } finally {
    await view.dispose();
  }
});
