/**
 * Both Android navigation systems on their own: One UI floats an overlay pill
 * with a separate compose button, Material uses a bottom bar or a wide-screen
 * rail with an extended FAB. Geometry is read from the rendered styles, so a
 * regression in insets, rail width or adaptive pill sizing fails here.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import defaultThemeVariables from "../../../generated-uniwind-default-theme-variables.json";
import type { MobileThemeVariables } from "../../lib/mobileTheme";

const device = vi.hoisted(() => ({
  width: 400,
  height: 800,
  floating: true,
  scale: 2,
  fontScale: 1,
}));
const insets = vi.hoisted(() => ({ top: 24, bottom: 12, left: 6, right: 4 }));
const sizing = vi.hoisted(() => ({ scale: 1, fabSize: 56 }));

vi.mock("react-native", () => ({
  Pressable: ({
    children,
    onPress,
    disabled,
    testID,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
    style,
  }: {
    children?: ReactNode;
    onPress?: () => void;
    disabled?: boolean;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean };
    style?: unknown;
  }) => (
    <button
      type="button"
      data-testid={testID}
      data-style={JSON.stringify(style ?? null)}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
  useWindowDimensions: () => ({
    width: device.width,
    height: device.height,
    scale: device.scale,
    fontScale: device.fontScale,
  }),
  View: ({
    children,
    testID,
    accessibilityRole,
    accessibilityLabel,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    style?: unknown;
  }) => (
    <div
      data-testid={testID}
      data-style={JSON.stringify(style ?? null)}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
    >
      {children}
    </div>
  ),
}));

vi.mock("react-native-safe-area-context", async () => {
  const React = await import("react");
  const SafeAreaInsetsContext = React.createContext<{
    top: number;
    bottom: number;
    left: number;
    right: number;
  } | null>(null);
  return {
    SafeAreaInsetsContext,
    useSafeAreaInsets: () => React.useContext(SafeAreaInsetsContext) ?? { ...insets },
  };
});

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => device.floating,
  useAppearancePreferences: () => ({
    themeVariables: defaultThemeVariables.light as MobileThemeVariables,
  }),
}));

vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ ...sizing, iconSize: 24 }),
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AndroidNavigationSurface } from "./AndroidNavigationSurface";
import { materialNavigationMetrics } from "./floatingNavigationMetrics";

/** Reads the inset the wrapped screen would see, through the same context. */
function InsetProbe() {
  return <span data-testid="inset-probe" data-left={useSafeAreaInsets().left} />;
}

async function mount(element: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(element));
  return {
    container,
    async renderAgain(next: ReactNode) {
      await act(async () => root.render(next));
    },
    async unmount() {
      await act(async () => root.unmount());
    },
  };
}

function surface(visible = true, canCompose = true) {
  return (
    <AndroidNavigationSurface
      visible={visible}
      activeId="devices"
      canCompose={canCompose}
      onSelect={() => {}}
      onCompose={() => {}}
    >
      <div data-testid="route-content" />
      <InsetProbe />
    </AndroidNavigationSurface>
  );
}

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

function styleOf(container: HTMLElement, testID: string): Record<string, unknown> {
  const element = query(container, testID);
  if (!element) throw new Error(`Missing ${testID}`);
  return JSON.parse(element.dataset.style ?? "null") as Record<string, unknown>;
}

it("renders the One UI floating overlay pill and a separate round compose button", async () => {
  device.floating = true;
  device.width = 400;
  const screen = await mount(surface());
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "navigation-compose")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();

  const wrapper = styleOf(screen.container, "one-ui-navigation");
  expect(wrapper.position).toBe("absolute");
  expect(wrapper.left).toBe(16);
  expect(wrapper.bottom).toBe(18);
  const pill = styleOf(screen.container, "one-ui-pill");
  expect(pill.width).toBe(288);
  expect(pill.height).toBe(56);
  await screen.unmount();
});

it("stacks the compose button above a full-width tab row on a narrow split", async () => {
  device.floating = true;
  device.width = 260;
  const screen = await mount(surface());
  expect(styleOf(screen.container, "one-ui-actions").flexDirection).toBe("column-reverse");
  const pill = styleOf(screen.container, "one-ui-pill");
  expect(pill.width).toBe(240);
  expect(pill.paddingHorizontal).toBe(0);
  expect(styleOf(screen.container, "navigation-compose").alignSelf).toBe("flex-end");
  // Stacked, the button moves above the pill; it never renders twice.
  expect(screen.container.querySelectorAll('[data-testid="navigation-compose"]')).toHaveLength(1);
  await screen.unmount();
});

it("keeps the One UI chrome below the header at 300x240 with 24/48 insets and 22pt text", async () => {
  device.floating = true;
  try {
    device.width = 300;
    device.height = 800;
    insets.top = 24;
    insets.bottom = 12;
    insets.left = 0;
    insets.right = 0;
    sizing.scale = 1.375;
    sizing.fabSize = 77;
    const screen = await mount(surface());
    // Stacked at the tall default, so the compose button already exists.
    const composeAtHeight = query(screen.container, "navigation-compose");

    device.height = 240;
    insets.bottom = 48;
    await screen.renderAgain(surface());
    const wrapper = styleOf(screen.container, "one-ui-navigation");
    const actions = styleOf(screen.container, "one-ui-actions");
    const compose = styleOf(screen.container, "navigation-compose");
    const pill = styleOf(screen.container, "one-ui-pill");

    // Exactly one Add, and every target stays a readable 48dp.
    expect(screen.container.querySelectorAll('[data-testid="navigation-compose"]')).toHaveLength(1);
    expect(compose.width).toBeGreaterThanOrEqual(48);
    expect(compose.height).toBeGreaterThanOrEqual(48);
    expect(pill.height).toBeGreaterThanOrEqual(48);
    const tabWidth = ((pill.width as number) - 2 * (pill.paddingHorizontal as number) - 2) / 4;
    expect(tabWidth).toBeGreaterThanOrEqual(48);
    for (const tab of screen.container.querySelectorAll<HTMLElement>(
      '[data-testid^="navigation-destination-"]',
    )) {
      const style = JSON.parse(tab.dataset.style ?? "null") as { minHeight?: number };
      expect(style.minHeight).toBeGreaterThanOrEqual(48);
    }

    // The chrome's top edge never climbs into the header row.
    const chromeHeight =
      actions.flexDirection === "row"
        ? Math.max(compose.height as number, pill.height as number)
        : (compose.height as number) + (actions.gap as number) + (pill.height as number);
    expect(device.height - (wrapper.bottom as number) - chromeHeight).toBeGreaterThanOrEqual(
      insets.top + 48,
    );

    // The Add is the same element after the layout adapts: no remount.
    expect(query(screen.container, "navigation-compose")).toBe(composeAtHeight);
    await screen.unmount();
  } finally {
    device.width = 400;
    device.height = 800;
    insets.top = 24;
    insets.bottom = 12;
    insets.left = 6;
    insets.right = 4;
    sizing.scale = 1;
    sizing.fabSize = 56;
  }
});

it("compacts the Material bar and compose button instead of covering the header at 300x240", async () => {
  device.floating = false;
  try {
    device.width = 300;
    device.height = 240;
    insets.top = 24;
    insets.bottom = 48;
    insets.left = 0;
    insets.right = 0;
    sizing.scale = 1.375;
    sizing.fabSize = 77;
    const screen = await mount(surface());
    const route = query(screen.container, "route-content");
    const bar = styleOf(screen.container, "material-navigation-bar");
    const fab = styleOf(screen.container, "material-extended-fab");
    const metrics = materialNavigationMetrics({
      height: device.height,
      topInset: insets.top,
      bottomInset: insets.bottom,
      scale: sizing.scale,
      fabSize: sizing.fabSize,
    });

    // One Add, and every destination keeps a 48dp target with no label row.
    expect(screen.container.querySelectorAll('[data-testid="material-extended-fab"]')).toHaveLength(
      1,
    );
    expect(metrics.compact).toBe(true);
    expect(bar.paddingTop).toBe(metrics.paddingTop);
    expect(fab.height).toBe(metrics.fabSize);
    expect(fab.bottom).toBe(metrics.fabBottom);
    for (const tab of screen.container.querySelectorAll<HTMLElement>(
      '[data-testid^="navigation-destination-"]',
    )) {
      const style = JSON.parse(tab.dataset.style ?? "null") as { minHeight?: number };
      expect(style.minHeight).toBeGreaterThanOrEqual(48);
      expect(tab.textContent).toBe("");
    }

    // The chrome's top edge stays below the 48dp header row under the inset.
    const barHeight = metrics.paddingTop + metrics.itemHeight + insets.bottom + 1;
    expect(device.height - barHeight - metrics.fabBottom - metrics.fabSize).toBeGreaterThanOrEqual(
      insets.top + 48,
    );

    // A taller window restores the labelled bar without remounting the route.
    device.height = 800;
    await screen.renderAgain(surface());
    expect(styleOf(screen.container, "material-navigation-bar").paddingTop).toBe(8);
    expect(query(screen.container, "material-navigation-bar")?.textContent).toContain("Devices");
    expect(query(screen.container, "route-content")).toBe(route);
    await screen.unmount();
  } finally {
    device.width = 400;
    device.height = 800;
    insets.top = 24;
    insets.bottom = 12;
    insets.left = 6;
    insets.right = 4;
    sizing.scale = 1;
    sizing.fabSize = 56;
  }
});

it("renders the Material bottom bar and extended FAB on a phone", async () => {
  device.floating = false;
  device.width = 400;
  const screen = await mount(surface());
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).not.toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  // No rail: the page keeps the whole left cutout.
  expect(query(screen.container, "inset-probe")?.getAttribute("data-left")).toBe("6");

  const fab = styleOf(screen.container, "material-extended-fab");
  expect(fab.right).toBe(20);
  // The bar is in flow under the content, so the FAB only floats above it.
  expect(fab.bottom).toBe(16);
  await screen.unmount();
});

it("renders the Material side rail instead of the bar on a wide screen", async () => {
  device.floating = false;
  device.width = 800;
  device.height = 800;
  const screen = await mount(surface());
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();

  const rail = styleOf(screen.container, "material-navigation-rail");
  expect(rail.minWidth).toBe(78);
  expect(rail.maxWidth).toBe(126);
  // The rail owns the left edge, cutout included: the page beside it reads 0.
  expect(query(screen.container, "inset-probe")?.getAttribute("data-left")).toBe("0");
  const fab = styleOf(screen.container, "material-extended-fab");
  // No bottom bar: the FAB clears the gesture inset itself.
  expect(fab.bottom).toBe(28);
  expect(fab.right).toBe(20);
  await screen.unmount();
});

it("uses the bottom bar when a short wide split cannot fit the rail", async () => {
  device.floating = false;
  device.width = 712;
  device.height = 240;
  const screen = await mount(surface());
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  await screen.unmount();
});

it("moves a fitting rail to the bar once enlarged system fonts no longer fit", async () => {
  device.floating = false;
  device.width = 800;
  device.height = 380;
  try {
    const screen = await mount(surface());
    const route = query(screen.container, "route-content");
    expect(query(screen.container, "material-navigation-rail")).not.toBeNull();

    device.fontScale = 2;
    await screen.renderAgain(surface());
    expect(query(screen.container, "material-navigation-rail")).toBeNull();
    expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
    // Same destinations and active tab; only the chrome changes.
    expect(
      query(screen.container, "navigation-destination-devices")?.getAttribute("aria-selected"),
    ).toBe("true");
    expect(query(screen.container, "route-content")).toBe(route);
    await screen.unmount();
  } finally {
    device.width = 400;
    device.height = 800;
    device.fontScale = 1;
  }
});

it("pins the rail to the 337/338dp boundary of the physical pixel line", async () => {
  device.floating = false;
  device.width = 800;
  device.height = 337;
  device.scale = 2.75;
  try {
    const screen = await mount(surface());
    // 15sp at 2.75x is 41.25 px: the line takes 42 px (15.27dp), so 337dp is
    // one pixel short of four labelled rows and the bar takes over.
    expect(query(screen.container, "material-navigation-rail")).toBeNull();
    expect(query(screen.container, "material-navigation-bar")).not.toBeNull();

    device.height = 338;
    await screen.renderAgain(surface());
    expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
    expect(query(screen.container, "material-navigation-bar")).toBeNull();
    await screen.unmount();
  } finally {
    device.width = 400;
    device.height = 800;
    device.scale = 2;
  }
});

it("renders no chrome when the surface is hidden, but keeps the route mounted", async () => {
  device.floating = true;
  const screen = await mount(surface(false));
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("renders no Material chrome when hidden on a wide screen", async () => {
  device.floating = false;
  device.width = 800;
  const screen = await mount(surface(false));
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("hides the compose action when pairing is unavailable", async () => {
  device.floating = true;
  device.width = 400;
  device.height = 800;
  let screen = await mount(surface(true, false));
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  await screen.unmount();

  // Stacked still follows the gate: nothing appears above the tabs either.
  device.width = 260;
  screen = await mount(surface(true, false));
  expect(styleOf(screen.container, "one-ui-actions").flexDirection).toBe("column-reverse");
  expect(query(screen.container, "navigation-compose")).toBeNull();
  await screen.unmount();
  device.width = 400;

  device.floating = false;
  screen = await mount(surface(true, false));
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  await screen.unmount();

  // The wide-screen rail navigates without a compose button of its own; the
  // extended FAB is the only compose surface and it follows the same gate.
  device.width = 800;
  screen = await mount(surface(true, false));
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  await screen.unmount();
});

it("names the tab list and every tab control in each navigation layout", async () => {
  device.floating = true;
  device.width = 400;
  let screen = await mount(surface());
  try {
    expect(query(screen.container, "one-ui-pill")?.getAttribute("aria-label")).toBe(
      "Main navigation",
    );
    const tabs = [
      ...screen.container.querySelectorAll<HTMLElement>('[data-testid^="navigation-destination-"]'),
    ];
    expect(tabs.map((tab) => tab.getAttribute("aria-label"))).toEqual([
      "Favorites",
      "Devices",
      "Windows",
      "Settings",
    ]);
    expect(tabs.every((tab) => tab.getAttribute("role") === "tab")).toBe(true);
    expect(query(screen.container, "navigation-compose")?.getAttribute("aria-label")).toBe(
      "Add Mac",
    );
  } finally {
    await screen.unmount();
  }

  device.floating = false;
  screen = await mount(surface());
  try {
    expect(query(screen.container, "material-navigation-bar")?.getAttribute("aria-label")).toBe(
      "Main navigation",
    );
    expect(query(screen.container, "material-extended-fab")?.getAttribute("aria-label")).toBe(
      "Add Mac",
    );
  } finally {
    await screen.unmount();
  }

  device.width = 800;
  screen = await mount(surface());
  try {
    expect(query(screen.container, "material-navigation-rail")?.getAttribute("aria-label")).toBe(
      "Main navigation",
    );
  } finally {
    await screen.unmount();
    device.width = 400;
  }
});

it("selects a destination, composes and marks the active tab", async () => {
  device.floating = true;
  const selected: string[] = [];
  const composed = vi.fn();
  const screen = await mount(
    <AndroidNavigationSurface
      visible
      activeId="windows"
      canCompose
      onSelect={(id) => selected.push(id)}
      onCompose={composed}
    >
      <div />
    </AndroidNavigationSurface>,
  );
  await act(async () => query(screen.container, "navigation-destination-windows")?.click());
  await act(async () => query(screen.container, "navigation-compose")?.click());
  expect(selected).toEqual(["windows"]);
  expect(composed).toHaveBeenCalledTimes(1);
  expect(
    query(screen.container, "navigation-destination-windows")?.getAttribute("aria-selected"),
  ).toBe("true");
  expect(
    query(screen.container, "navigation-destination-devices")?.getAttribute("aria-selected"),
  ).toBe("false");
  await screen.unmount();
});
