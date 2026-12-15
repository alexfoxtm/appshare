/**
 * Home on the iPhone Duo: Back, the three tabs, the screen's actions and
 * Appearance settings all on the right-edge rail, in that order.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  Platform: { OS: "ios", isPad: false },
  View: ({
    children,
    testID,
    accessibilityRole,
  }: {
    children?: ReactNode;
    testID?: string;
    accessibilityRole?: string;
  }) => (
    <div data-testid={testID} role={accessibilityRole}>
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll="true">{children}</div>,
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { selected?: boolean };
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      role={accessibilityRole}
      aria-selected={accessibilityState?.selected}
      onClick={onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: 0 }),
}));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({ hasHinge: true }),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children, testID }: { children?: ReactNode; testID?: string }) => (
    <div data-testid={testID}>{children}</div>
  ),
}));

import { ConnectionsDuoRail } from "./ConnectionsDuoRail";

type Props = Parameters<typeof ConnectionsDuoRail>[0];

async function mount(overrides: Partial<Props> = {}) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const handlers = {
    onBack: vi.fn(),
    onChangeTab: vi.fn(),
    onToggleSearch: vi.fn(),
    onToggleLayout: vi.fn(),
    onAddMac: vi.fn(),
    onNetwork: vi.fn(),
    onAppearance: vi.fn(),
  };
  const props: Props = {
    tab: "devices",
    searchOpen: false,
    layout: "grid",
    appearanceGlyph: <span data-glyph="person" />,
    ...handlers,
    ...overrides,
  };
  await act(async () => root.render(<ConnectionsDuoRail {...props} />));
  const rail = container.querySelector<HTMLElement>('[data-testid="connections-duo-rail"]')!;
  return {
    handlers,
    rail,
    labels: () =>
      [...rail.querySelectorAll("button")].map((button) => button.getAttribute("aria-label")),
    button: (label: string) =>
      rail.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    dispose: () => act(async () => root.unmount()),
  };
}

test("puts Back, the tabs, the actions and Appearance on the rail in order", async () => {
  const ui = await mount();
  try {
    expect(ui.labels()).toEqual([
      "Back",
      "Favorites",
      "Devices",
      "Windows",
      "Search",
      "Show list view",
      "Add Mac",
      "AppShare Network",
      "Appearance settings",
    ]);
    // Appearance settings is pinned to the rail's foot, with its avatar glyph.
    const bottom = ui.rail.querySelector('[data-testid="duo-edge-rail-bottom"]')!;
    expect(
      bottom.querySelector('button[aria-label="Appearance settings"] [data-glyph]'),
    ).not.toBeNull();
    // The tabs are one tab list, with the current tab selected.
    const tabs = ui.rail.querySelectorAll('[role="tablist"] button[role="tab"]');
    expect(tabs).toHaveLength(3);
    expect(ui.button("Devices")!.getAttribute("aria-selected")).toBe("true");
    expect(ui.button("Favorites")!.getAttribute("aria-selected")).toBe("false");
  } finally {
    await ui.dispose();
  }
});

test("each rail control does what the old top row and tab bar did", async () => {
  const ui = await mount();
  try {
    act(() => ui.button("Back")!.click());
    act(() => ui.button("Windows")!.click());
    act(() => ui.button("Search")!.click());
    act(() => ui.button("Show list view")!.click());
    act(() => ui.button("Add Mac")!.click());
    act(() => ui.button("AppShare Network")!.click());
    act(() => ui.button("Appearance settings")!.click());
    expect(ui.handlers.onBack).toHaveBeenCalledTimes(1);
    expect(ui.handlers.onChangeTab).toHaveBeenCalledWith("windows");
    expect(ui.handlers.onToggleSearch).toHaveBeenCalledTimes(1);
    expect(ui.handlers.onToggleLayout).toHaveBeenCalledTimes(1);
    expect(ui.handlers.onAddMac).toHaveBeenCalledTimes(1);
    expect(ui.handlers.onNetwork).toHaveBeenCalledTimes(1);
    expect(ui.handlers.onAppearance).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

test("drops Back at the root and Add Mac without pairing, and flips its toggles", async () => {
  const ui = await mount({ onBack: null, onAddMac: null, searchOpen: true, layout: "list" });
  try {
    expect(ui.labels()).toEqual([
      "Favorites",
      "Devices",
      "Windows",
      "Clear search",
      "Show grid view",
      "AppShare Network",
      "Appearance settings",
    ]);
  } finally {
    await ui.dispose();
  }
});
