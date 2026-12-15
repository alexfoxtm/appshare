// @vitest-environment jsdom

/**
 * The root navigation host around the real stack: it must offer the shared
 * surface on root destinations, keep the full-screen Mirror and Terminal
 * routes bare, and send tab/compose presses to the navigator.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({ OS: "android" as "android" | "ios" }));
const device = vi.hoisted(() => ({ width: 400 }));
const appearance = vi.hoisted(() => ({ floating: true }));

const navigation = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { routeName: "Connections" };
  const controls = {
    state,
    navigate: vi.fn(),
    getState: () => ({ index: 0, routes: [{ name: state.routeName }] }),
    addListener: (_event: string, listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    setRoute(name: string) {
      state.routeName = name;
      for (const listener of listeners) listener();
    },
  };
  return controls;
});

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => navigation,
}));

vi.mock("react-native", () => ({
  Platform: native,
  Pressable: ({
    children,
    onPress,
    testID,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
  }: {
    children?: ReactNode;
    onPress?: () => void;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean };
  }) => (
    <button
      type="button"
      data-testid={testID}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      onClick={onPress}
    >
      {children}
    </button>
  ),
  useWindowDimensions: () => ({ width: device.width, height: 800, scale: 2, fontScale: 1 }),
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
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 24, bottom: 12, left: 0, right: 0 }),
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => appearance.floating,
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { RootNavigationHost } from "./RootNavigationHost";

beforeEach(() => {
  navigation.navigate.mockClear();
  native.OS = "android";
  device.width = 400;
  appearance.floating = true;
});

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

function host() {
  return (
    <RootNavigationHost>
      <div data-testid="route-content" />
    </RootNavigationHost>
  );
}

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

it("shows the shared surface on Connections", async () => {
  navigation.setRoute("Connections");
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-navigation")).not.toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("leaves the Mirror route without root navigation chrome", async () => {
  navigation.setRoute("Mirror");
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("leaves the Terminal route without root navigation chrome", async () => {
  navigation.setRoute("HomeTerminal");
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  await screen.unmount();
});

it("navigates back to Connections from a home tab", async () => {
  navigation.setRoute("SettingsAppearance");
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-devices")?.click());
  expect(navigation.navigate).toHaveBeenCalledWith("Connections");
  await screen.unmount();
});

it("opens Settings from its tab", async () => {
  navigation.setRoute("Connections");
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-settings")?.click());
  expect(navigation.navigate).toHaveBeenCalledWith("SettingsAppearance");
  await screen.unmount();
});

it("asks Connections to compose a new pairing", async () => {
  navigation.setRoute("Connections");
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-compose")?.click());
  expect(navigation.navigate).toHaveBeenCalledWith("Connections", {
    compose: expect.any(Number),
  });
  await screen.unmount();
});

it("keeps Android chrome off iOS", async () => {
  native.OS = "ios";
  navigation.setRoute("Connections");
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});
