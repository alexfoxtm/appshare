// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist.
// @vitest-environment jsdom

/**
 * End-to-end through the real appearance provider: pressing a Navigation row
 * changes the stored preference and the rendered surface in the same tree.
 * Also proves the navigator subtree never remounts across routes, styles and
 * widths, and that the scroll clearance covers the floating chrome.
 */

import { act, useEffect, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

const device = vi.hoisted(() => ({ width: 400, height: 800, scale: 2, fontScale: 1 }));
const manufacturer = vi.hoisted(() => ({ name: "Google" as string | null }));
const store = vi.hoisted(() => ({
  atom: null as unknown,
  registry: null as unknown,
  saved: [] as unknown[],
}));

const navigation = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { routeName: "Connections" };
  const actions: unknown[] = [];
  return {
    state,
    actions,
    dispatch: (action: unknown) => {
      actions.push(action);
      const routed = action as { type?: string; payload?: { name?: string } };
      if ((routed.type === "POP_TO" || routed.type === "NAVIGATE") && routed.payload?.name) {
        state.routeName = routed.payload.name;
        for (const listener of listeners) listener();
      }
    },
    getState: () => ({
      index: state.routeName === "Connections" ? 0 : 1,
      routes:
        state.routeName === "Connections"
          ? [{ name: "Connections" }]
          : [{ name: "Connections" }, { name: state.routeName }],
    }),
    addListener: (_event: string, listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    setRoute(name: string) {
      state.routeName = name;
      for (const listener of listeners) listener();
    },
  };
});

vi.mock("react-native", () => ({
  Platform: { OS: "android" },
  AppState: { addEventListener: () => ({ remove: () => {} }) },
  Appearance: {
    getColorScheme: () => "light",
    setColorScheme: () => {},
  },
  useColorScheme: () => "light",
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
      React.useContext(SafeAreaInsetsContext) ?? { top: 24, bottom: 12, left: 0, right: 0 },
  };
});

vi.mock("uniwind", () => ({
  ScopedTheme: ({ children }: { children?: ReactNode }) => children,
  ScopedVariables: ({ children }: { children?: ReactNode }) => children,
  Uniwind: { updateCSSVariables: () => {} },
}));

vi.mock("expo-device", () => ({
  get manufacturer() {
    return manufacturer.name;
  },
}));

vi.mock("../../connection/homePairing", () => ({
  home: { isHomePairingAvailable: () => true },
}));

vi.mock("../../state/preferences", async () => {
  const { Atom, AsyncResult } = await import("effect/reactivity");
  const atom = Atom.make(AsyncResult.success({}));
  store.atom = atom;
  return {
    mobilePreferencesAtom: atom,
    mobilePreferencesLoadStateAtom: Atom.make({ status: "idle", error: null, canRetry: false }),
    mobilePreferencesSaveStateAtom: Atom.make({ status: "idle", error: null, canRetry: false }),
    retryMobilePreferences: {},
    retryMobilePreferencesLoad: {},
    saveMobilePreferences: {},
  };
});

vi.mock("../../state/use-atom-command", async () => {
  const { AsyncResult } = await import("effect/reactivity");
  return {
    useAtomCommand:
      () =>
      (
        update:
          | Record<string, unknown>
          | { transform: (current: Record<string, unknown>) => Record<string, unknown> },
      ) => {
        const registry = store.registry as {
          get: (atom: unknown) => unknown;
          set: (atom: unknown, value: unknown) => void;
        };
        const current = registry.get(store.atom) as { value?: Record<string, unknown> };
        const value = AsyncResult.isSuccess(current as never) ? (current.value ?? {}) : {};
        const patch =
          "transform" in update && typeof update.transform === "function"
            ? update.transform(value)
            : (update as Record<string, unknown>);
        store.saved.push(patch);
        registry.set(store.atom, AsyncResult.success({ ...value, ...patch }));
        return Promise.resolve({});
      },
  };
});

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => navigation,
  useRoute: () => ({ name: navigation.state.routeName }),
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

vi.mock("../../components/ui/ListChoiceRow", () => ({
  ListChoiceRow: ({
    label,
    selected,
    onPress,
  }: {
    label: string;
    selected: boolean;
    onPress: () => void;
  }) => (
    <button type="button" aria-pressed={selected} onClick={onPress}>
      {label}
    </button>
  ),
}));

vi.mock("../settings/components/SettingsSection", () => ({
  SettingsSection: ({ title, children }: { title?: string; children?: ReactNode }) => (
    <section>
      {title}
      {children}
    </section>
  ),
}));

import { RegistryContext } from "@effect/atom-react";
import { AsyncResult, AtomRegistry } from "effect/reactivity";

import { AppearancePreferencesProvider } from "../settings/appearance/AppearancePreferencesProvider";
import { AndroidNavigationAppearanceSection } from "../settings/appearance/sections/AndroidNavigationAppearanceSection";
import { RootNavigationHost } from "./RootNavigationHost";
import { useNavigationContentClearance } from "./useNavigationContentClearance";

interface ProbeState {
  readonly mounts: { current: number };
  readonly unmounts: { current: number };
  clearance: number;
}

/* oxlint-disable react/immutability -- The probe counts its own mounts for the test. */
function Probe(props: { readonly probe: ProbeState }) {
  useEffect(() => {
    props.probe.mounts.current += 1;
    return () => {
      props.probe.unmounts.current += 1;
    };
  }, [props.probe]);
  props.probe.clearance = useNavigationContentClearance();
  return <div data-testid="probe" />;
}
/* oxlint-enable react/immutability */

let registry: ReturnType<typeof AtomRegistry.make>;

beforeEach(() => {
  registry = AtomRegistry.make();
  store.registry = registry;
  store.saved.length = 0;
  registry.set(store.atom as never, AsyncResult.success({}));
  navigation.actions.length = 0;
  navigation.setRoute("Connections");
  device.width = 400;
  device.height = 800;
  device.scale = 2;
  device.fontScale = 1;
  manufacturer.name = "Google";
});

async function mountApp(probe: ProbeState) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const app = () => (
    <RegistryContext.Provider value={registry}>
      <AppearancePreferencesProvider>
        <AndroidNavigationAppearanceSection />
        <RootNavigationHost>
          <Probe probe={probe} />
        </RootNavigationHost>
      </AppearancePreferencesProvider>
    </RegistryContext.Provider>
  );
  await act(async () => root.render(app()));
  return {
    container,
    async renderAgain() {
      await act(async () => root.render(app()));
    },
    async unmount() {
      await act(async () => root.unmount());
    },
  };
}

function newProbe(): ProbeState {
  return { mounts: { current: 0 }, unmounts: { current: 0 }, clearance: 0 };
}

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

function choice(container: HTMLElement, label: string) {
  return [...container.querySelectorAll<HTMLButtonElement>("button")].find(
    (button) => button.textContent === label,
  );
}

it("propagates the Navigation preference into the rendered surface and its clearance", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);

  // No stored preference on a non-Samsung device: Material bar + FAB.
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(probe.clearance).toBe(56 + 32);

  await act(async () => choice(screen.container, "One UI")?.click());

  expect(store.saved).toEqual([{ androidNavigationStyle: "one-ui" }]);
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  // Pill height 56 + bottom margin 6 + shadow 8 + gesture inset 12.
  expect(probe.clearance).toBe(56 + 6 + 8 + 12);

  await act(async () => choice(screen.container, "Material")?.click());

  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(probe.clearance).toBe(56 + 32);
  await screen.unmount();
});

it("hides the compose action and its reserve on Settings pages", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);
  expect(query(screen.container, "material-extended-fab")).not.toBeNull();
  expect(probe.clearance).toBe(56 + 32);

  navigation.setRoute("SettingsAppearance");
  await screen.renderAgain();
  // The navigation chrome stays; only the Add Mac action and its space go.
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "material-extended-fab")).toBeNull();
  expect(probe.clearance).toBe(0);

  navigation.setRoute("Connections");
  await screen.renderAgain();
  expect(query(screen.container, "material-extended-fab")).not.toBeNull();
  expect(probe.clearance).toBe(56 + 32);
  await screen.unmount();
});

it("defaults to One UI on Samsung without a stored preference", async () => {
  manufacturer.name = "Samsung";
  const probe = newProbe();
  const screen = await mountApp(probe);
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  await screen.unmount();
});

it("keeps the navigator subtree mounted across routes, styles and widths", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);
  expect(probe.mounts.current).toBe(1);

  navigation.setRoute("Mirror");
  await screen.renderAgain();
  expect(query(screen.container, "one-ui-pill")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();

  navigation.setRoute("Connections");
  await screen.renderAgain();

  await act(async () => choice(screen.container, "One UI")?.click());
  expect(query(screen.container, "one-ui-pill")).not.toBeNull();

  await act(async () => choice(screen.container, "Material")?.click());
  device.width = 800;
  await screen.renderAgain();
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  // The rail leaves the gesture area to the FAB.
  expect(probe.clearance).toBe(56 + 32 + 12);

  device.width = 400;
  await screen.renderAgain();

  expect(probe.mounts.current).toBe(1);
  expect(probe.unmounts.current).toBe(0);
  await screen.unmount();
});

it("returns to existing routes instead of pushing duplicates", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);

  await act(async () => query(screen.container, "navigation-destination-settings")?.click());
  expect(navigation.actions).toEqual([
    { type: "NAVIGATE", payload: { name: "SettingsAppearance", params: undefined } },
  ]);

  await act(async () => query(screen.container, "navigation-destination-devices")?.click());
  expect(navigation.actions[1]).toEqual({
    type: "POP_TO",
    payload: { name: "Connections", params: undefined },
  });

  await act(async () => query(screen.container, "material-extended-fab")?.click());
  expect(navigation.actions[2]).toEqual({
    type: "POP_TO",
    payload: { name: "Connections", params: { compose: expect.any(Number) } },
  });
  await screen.unmount();
});

it("switches a short wide rail to the bar and reserves the bar clearance at high font scale", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);

  device.width = 800;
  await screen.renderAgain();
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  // The rail leaves the gesture area to the FAB.
  expect(probe.clearance).toBe(56 + 32 + 12);

  // Enlarged system text no longer fits four labelled rows in 380dp: the
  // surface falls back to its in-flow bar, so the reserve drops the inset too.
  device.height = 380;
  device.fontScale = 2;
  await screen.renderAgain();
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(probe.clearance).toBe(56 + 32);
  await screen.unmount();
});

it("reserves rail clearance only above the 337dp physical pixel boundary", async () => {
  const probe = newProbe();
  const screen = await mountApp(probe);

  device.width = 800;
  device.height = 337;
  device.scale = 2.75;
  await screen.renderAgain();
  // 15sp at 2.75x takes 42 whole pixels (15.27dp), so four rows need 337.09dp:
  // the surface draws the bar and the reserve follows it.
  expect(query(screen.container, "material-navigation-rail")).toBeNull();
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(probe.clearance).toBe(56 + 32);

  device.height = 338;
  await screen.renderAgain();
  expect(query(screen.container, "material-navigation-rail")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(probe.clearance).toBe(56 + 32 + 12);
  await screen.unmount();
});
