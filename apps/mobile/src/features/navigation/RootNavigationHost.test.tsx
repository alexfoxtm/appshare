// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist.
// @vitest-environment jsdom

/**
 * The root navigation host around the stack: it offers the shared surface on
 * root destinations, keeps the full-screen Mirror and Terminal routes bare,
 * sends tab/compose presses to the existing routes, and never remounts the
 * navigator subtree while routes or navigation styles change.
 */

import { act, useEffect, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import defaultThemeVariables from "../../../generated-uniwind-default-theme-variables.json";
import type { MobileThemeVariables } from "../../lib/mobileTheme";

const native = vi.hoisted(() => ({ OS: "android" as "android" | "ios" }));
const device = vi.hoisted(() => ({ width: 400 }));
const appearance = vi.hoisted(() => ({ floating: true }));
const pairing = vi.hoisted(() => ({ available: true }));

const navigation = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { routeName: "Connections", stack: null as string[] | null };
  const actions: unknown[] = [];
  const routesOf = () =>
    state.stack ??
    (state.routeName === "Connections" ? ["Connections"] : ["Connections", state.routeName]);
  return {
    state,
    actions,
    dispatch: (action: unknown) => {
      actions.push(action);
    },
    getState: () => {
      const routes = routesOf();
      return { index: routes.length - 1, routes: routes.map((name) => ({ name })) };
    },
    addListener: (_event: string, listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    setRoute(name: string, stack?: string[]) {
      state.routeName = name;
      state.stack = stack ?? null;
      for (const listener of listeners) listener();
    },
  };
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
    style,
  }: {
    children?: ReactNode;
    onPress?: () => void;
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
    useSafeAreaInsets: () =>
      React.useContext(SafeAreaInsetsContext) ?? { top: 24, bottom: 12, left: 6, right: 4 },
  };
});

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => appearance.floating,
  useAppearancePreferences: () => ({
    themeVariables: defaultThemeVariables.light as MobileThemeVariables,
  }),
}));

vi.mock("../../connection/homePairing", () => ({
  home: { isHomePairingAvailable: () => pairing.available },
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

import { RootNavigationHost } from "./RootNavigationHost";

beforeEach(() => {
  navigation.actions.length = 0;
  navigation.setRoute("Connections");
  native.OS = "android";
  device.width = 400;
  appearance.floating = true;
  pairing.available = true;
});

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

function host(probe?: {
  readonly mounts: { current: number };
  readonly unmounts: { current: number };
}) {
  return (
    <RootNavigationHost>
      {probe ? <Probe probe={probe} /> : <div data-testid="route-content" />}
    </RootNavigationHost>
  );
}

/* oxlint-disable react/immutability -- The probe counts its own mounts for the test. */
function Probe(props: {
  readonly probe: { readonly mounts: { current: number }; readonly unmounts: { current: number } };
}) {
  useEffect(() => {
    props.probe.mounts.current += 1;
    return () => {
      props.probe.unmounts.current += 1;
    };
  }, [props.probe]);
  return <div data-testid="route-content" />;
}
/* oxlint-enable react/immutability */

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

it("shows the shared surface on Connections", async () => {
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});

it("keeps the switcher but drops compose when pairing is unavailable", async () => {
  pairing.available = false;
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  await screen.unmount();
});

it("leaves the Mirror route without root navigation chrome", async () => {
  navigation.setRoute("Mirror");
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-pill")).toBeNull();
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
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  await screen.unmount();
});

it("returns to the existing Connections route from a home tab", async () => {
  navigation.setRoute("SettingsAppearance");
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-devices")?.click());
  expect(navigation.actions).toEqual([
    { type: "POP_TO", payload: { name: "Connections", params: undefined } },
  ]);
  await screen.unmount();
});

it("opens Settings from its tab without duplicating it", async () => {
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-settings")?.click());
  expect(navigation.actions).toEqual([
    { type: "NAVIGATE", payload: { name: "SettingsAppearance", params: undefined } },
  ]);
  await screen.unmount();
});

it("reuses the Settings route from a settings subroute", async () => {
  navigation.setRoute("SettingsAppShareNetwork", [
    "Connections",
    "SettingsAppearance",
    "SettingsAppShareNetwork",
  ]);
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-settings")?.click());
  expect(navigation.actions).toEqual([
    { type: "POP_TO", payload: { name: "SettingsAppearance", params: undefined } },
  ]);
  await screen.unmount();
});

it("names the tab that steps back from a settings subroute", async () => {
  navigation.setRoute("SettingsAppShareNetwork", [
    "Connections",
    "SettingsAppearance",
    "SettingsAppShareNetwork",
  ]);
  const screen = await mount(host());
  const settings = query(screen.container, "navigation-destination-settings");
  expect(settings?.getAttribute("aria-label")).toBe("Settings");
  expect(settings?.getAttribute("aria-selected")).toBe("true");
  await act(async () => settings?.click());
  expect(navigation.actions).toEqual([
    { type: "POP_TO", payload: { name: "SettingsAppearance", params: undefined } },
  ]);
  await screen.unmount();
});

it("switches the home tab in place while Connections is open", async () => {
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-destination-windows")?.click());
  expect(navigation.actions).toEqual([]);
  expect(
    query(screen.container, "navigation-destination-windows")?.getAttribute("aria-selected"),
  ).toBe("true");
  expect(
    query(screen.container, "navigation-destination-devices")?.getAttribute("aria-selected"),
  ).toBe("false");
  await screen.unmount();
});

it("hides the compose action on Settings, which has no Mac to add", async () => {
  navigation.setRoute("SettingsAppearance");
  const screen = await mount(host());
  // The switcher stays; only the pairing action goes.
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "navigation-compose")).toBeNull();
  await screen.unmount();
});

it("asks Connections to compose a new pairing", async () => {
  const screen = await mount(host());
  await act(async () => query(screen.container, "navigation-compose")?.click());
  expect(navigation.actions).toEqual([
    { type: "POP_TO", payload: { name: "Connections", params: { compose: expect.any(Number) } } },
  ]);
  await screen.unmount();
});

it("never remounts the navigator subtree across routes, styles and widths", async () => {
  const probe = { mounts: { current: 0 }, unmounts: { current: 0 } };
  const screen = await mount(host(probe));
  expect(probe.mounts.current).toBe(1);

  navigation.setRoute("Mirror");
  await screen.renderAgain(host(probe));
  expect(query(screen.container, "one-ui-pill")).toBeNull();

  navigation.setRoute("Connections");
  await screen.renderAgain(host(probe));

  appearance.floating = false;
  await screen.renderAgain(host(probe));
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();

  device.width = 800;
  await screen.renderAgain(host(probe));
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();

  device.width = 400;
  appearance.floating = true;
  await screen.renderAgain(host(probe));

  expect(probe.mounts.current).toBe(1);
  expect(probe.unmounts.current).toBe(0);
  await screen.unmount();
});

it("keeps Android chrome off iOS", async () => {
  native.OS = "ios";
  const screen = await mount(host());
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(query(screen.container, "route-content")).not.toBeNull();
  await screen.unmount();
});
