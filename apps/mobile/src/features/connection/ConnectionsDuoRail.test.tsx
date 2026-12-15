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
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    accessibilityRole?: string;
    style?: object;
  }) => (
    <div data-testid={testID} role={accessibilityRole} style={style}>
      {children}
    </div>
  ),
  ScrollView: ({
    children,
    contentContainerStyle,
  }: {
    children?: ReactNode;
    contentContainerStyle?: { alignItems?: string; gap?: number };
  }) => (
    <div
      data-scroll="true"
      data-align={contentContainerStyle?.alignItems}
      data-gap={contentContainerStyle?.gap}
    >
      {children}
    </div>
  ),
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    onPress,
    style,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { selected?: boolean };
    onPress?: () => void;
    style?: object | ((state: { pressed: boolean }) => object);
  }) => {
    const resolved = typeof style === "function" ? style({ pressed: false }) : style;
    return (
      <button
        aria-label={accessibilityLabel}
        role={accessibilityRole}
        aria-selected={accessibilityState?.selected}
        data-width={(resolved as { width?: number })?.width}
        data-height={(resolved as { height?: number })?.height}
        onClick={onPress}
      >
        {children}
      </button>
    );
  },
}));
vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: { isVisible: boolean; height: number }) => number) =>
    select({ isVisible: true, height: 300 }),
}));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: 0 }),
}));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({ hasHinge: true, width: 393, height: 852 }),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    testID,
    style,
    className,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
    className?: string;
  }) => (
    <div data-testid={testID} data-class={className} style={style}>
      {children}
    </div>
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

test("draws the exact edge column: 56 pt flush panel, 44 pt buttons, 4 pt gaps", async () => {
  const ui = await mount();
  try {
    const rail = ui.rail;
    expect(rail.style.position).toBe("absolute");
    expect(rail.style.top).toBe("0px");
    expect(rail.style.left).toBe("337px");
    expect(rail.style.height).toBe("852px");
    expect(rail.style.width).toBe("56px");
    expect(rail.style.borderRadius).toBe("0px");
    // The safe top and bottom, less the 1 pt border GlassSurface draws inside
    // the panel. The keyboard only reserves space while search is open.
    expect(rail.style.paddingTop).toBe("31px");
    expect(rail.style.paddingBottom).toBe("19px");
    expect(rail.style.paddingRight).toBe("0px");
    const scroll = rail.querySelector<HTMLElement>('[data-scroll="true"]')!;
    expect(scroll.getAttribute("data-align")).toBe("center");
    expect(scroll.getAttribute("data-gap")).toBe("4");
    const buttons = [...rail.querySelectorAll("button")];
    expect(buttons.length).toBeGreaterThan(0);
    for (const button of buttons) {
      expect([button.dataset.width, button.dataset.height]).toEqual(["44", "44"]);
    }
    // The switch shows the view it will open, not a menu glyph.
    expect(ui.button("Show list view")!.querySelector("i")!.getAttribute("data-icon")).toBe(
      "list.number",
    );
    const dividers = [...rail.querySelectorAll<HTMLElement>("div")].filter(
      (element) => element.style.height === "1px",
    );
    expect(dividers.length).toBeGreaterThan(0);
    for (const divider of dividers) expect(divider.style.width).toBe("24px");
    const bottom = rail.querySelector<HTMLElement>('[data-testid="duo-edge-rail-bottom"]')!;
    expect(bottom.style.gap).toBe("4px");
    expect(bottom.style.paddingBottom).toBe("2px");
    expect(bottom.style.paddingTop).toBe("");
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
    expect(ui.rail.style.height).toBe("852px");
    expect(ui.rail.style.paddingBottom).toBe("299px");
    expect(ui.button("Show grid view")!.querySelector("i")!.getAttribute("data-icon")).toBe(
      "square.grid.2x2",
    );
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
