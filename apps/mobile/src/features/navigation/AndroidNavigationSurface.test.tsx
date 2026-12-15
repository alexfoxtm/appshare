// @vitest-environment jsdom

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

const device = vi.hoisted(() => ({ width: 400, height: 800, floating: true }));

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
    scale: 2,
    fontScale: 1,
  }),
  View: ({
    children,
    testID,
    accessibilityRole,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    accessibilityRole?: string;
    style?: unknown;
  }) => (
    <div data-testid={testID} data-style={JSON.stringify(style ?? null)} role={accessibilityRole}>
      {children}
    </div>
  ),
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 24, bottom: 12, left: 6, right: 4 }),
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => device.floating,
  useAppearancePreferences: () => ({
    themeVariables: defaultThemeVariables.light as MobileThemeVariables,
  }),
}));

vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ scale: 1, fabSize: 56, iconSize: 24 }),
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { AndroidNavigationSurface } from "./AndroidNavigationSurface";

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
  expect(styleOf(screen.container, "one-ui-actions").flexDirection).toBe("column");
  const pill = styleOf(screen.container, "one-ui-pill");
  expect(pill.width).toBe(240);
  expect(pill.paddingHorizontal).toBe(0);
  expect(styleOf(screen.container, "navigation-compose").alignSelf).toBe("flex-end");
  // Stacked, the button moves above the pill; it never renders twice.
  expect(screen.container.querySelectorAll('[data-testid="navigation-compose"]')).toHaveLength(1);
  await screen.unmount();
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
  expect(rail.width).toBe(78);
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
  expect(styleOf(screen.container, "one-ui-actions").flexDirection).toBe("column");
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
