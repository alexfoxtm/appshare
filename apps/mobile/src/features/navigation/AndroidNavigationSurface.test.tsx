// @vitest-environment jsdom

/**
 * Both Android navigation systems on their own: One UI floats a pill with a
 * separate compose button, Material uses a bottom bar or a wide-screen rail
 * with an extended FAB. The switch between them is covered by the appearance
 * integration test; here each mode's controls must be exactly its own.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const device = vi.hoisted(() => ({ width: 400, floating: true }));

vi.mock("react-native", () => ({
  Pressable: ({
    children,
    onPress,
    disabled,
    testID,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
    className,
  }: {
    children?: ReactNode;
    onPress?: () => void;
    disabled?: boolean;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean };
    className?: string;
  }) => (
    <button
      type="button"
      data-testid={testID}
      data-class={className}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
  useWindowDimensions: () => ({ width: device.width, height: 800, scale: 2, fontScale: 1 }),
  View: ({
    children,
    testID,
    className,
    accessibilityRole,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    className?: string;
    accessibilityRole?: string;
    style?: unknown;
  }) => (
    <div
      data-testid={testID}
      data-class={className}
      data-style={JSON.stringify(style ?? null)}
      role={accessibilityRole}
    >
      {children}
    </div>
  ),
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 24, bottom: 12, left: 0, right: 0 }),
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => device.floating,
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { AndroidNavigationScaffold } from "./AndroidNavigationSurface";

async function mount(element: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(element));
  return {
    container,
    async unmount() {
      await act(async () => root.unmount());
    },
  };
}

function scaffold(
  overrides: {
    readonly activeId?: "favorites" | "devices" | "windows" | "settings" | null;
    readonly onSelect?: (id: string) => void;
    readonly onCompose?: () => void;
  } = {},
) {
  return (
    <AndroidNavigationScaffold
      activeId={overrides.activeId ?? "devices"}
      onSelect={overrides.onSelect ?? (() => {})}
      onCompose={overrides.onCompose ?? (() => {})}
    >
      <div data-testid="route-content" />
    </AndroidNavigationScaffold>
  );
}

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

it("renders the One UI floating pill and a separate round compose button", async () => {
  device.floating = true;
  const screen = await mount(scaffold());
  expect(query(screen.container, "one-ui-navigation")).not.toBeNull();
  expect(query(screen.container, "navigation-compose")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("renders the Material bottom bar and extended FAB on a phone", async () => {
  device.floating = false;
  device.width = 400;
  const screen = await mount(scaffold());
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).not.toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  await screen.unmount();
});

it("renders the Material side rail instead of the bar on a wide screen", async () => {
  device.floating = false;
  device.width = 800;
  const screen = await mount(scaffold());
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  await screen.unmount();
});

it("selects a destination and composes", async () => {
  device.floating = true;
  const selected: string[] = [];
  const composed = vi.fn();
  const screen = await mount(
    scaffold({ onSelect: (id) => selected.push(id), onCompose: composed }),
  );
  await act(async () => query(screen.container, "navigation-destination-windows")?.click());
  await act(async () => query(screen.container, "navigation-compose")?.click());
  expect(selected).toEqual(["windows"]);
  expect(composed).toHaveBeenCalledTimes(1);
  await screen.unmount();
});

it("marks the active destination", async () => {
  device.floating = false;
  device.width = 800;
  const screen = await mount(scaffold({ activeId: "windows" }));
  expect(
    query(screen.container, "navigation-destination-windows")?.getAttribute("aria-selected"),
  ).toBe("true");
  expect(
    query(screen.container, "navigation-destination-devices")?.getAttribute("aria-selected"),
  ).toBe("false");
  await screen.unmount();
});
