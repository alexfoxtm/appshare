// @vitest-environment jsdom

/**
 * The dead switch is gone: pressing a Navigation row changes the stored
 * preference and the root navigation surface re-renders into that style in
 * the same tree. This wires the real section and the real surface to a
 * stateful stand-in for the appearance provider, so a preference that no
 * consumer reads would fail here.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const preference = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { style: "material" as "one-ui" | "material" };
  return {
    get: () => state.style,
    set: (value: "one-ui" | "material") => {
      state.style = value;
      for (const listener of listeners) listener();
    },
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
});

vi.mock("react-native", () => ({
  Platform: { OS: "android" },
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
  useWindowDimensions: () => ({ width: 400, height: 800, scale: 2, fontScale: 1 }),
  View: ({ children, testID }: { children?: ReactNode; testID?: string }) => (
    <div data-testid={testID}>{children}</div>
  ),
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 24, bottom: 12, left: 0, right: 0 }),
}));

vi.mock("./AppearancePreferencesProvider", async () => {
  const React = await import("react");
  const { resolveAndroidFloatingTabs } = await import("../../../lib/androidNavigationStyle");
  const useStyle = () => React.useSyncExternalStore(preference.subscribe, preference.get);
  return {
    useAppearancePreferences: () => {
      const style = useStyle();
      return {
        isReady: true,
        androidNavigationStyle: style,
        setAndroidNavigationStyle: preference.set,
      };
    },
    useAndroidFloatingTabs: () => resolveAndroidFloatingTabs("android", useStyle()),
  };
});

vi.mock("../../../components/ui/ListChoiceRow", () => ({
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

vi.mock("../components/SettingsSection", () => ({
  SettingsSection: ({ title, children }: { title?: string; children?: ReactNode }) => (
    <section>
      {title}
      {children}
    </section>
  ),
}));

vi.mock("../../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));

vi.mock("../../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

import { AndroidNavigationScaffold } from "../../navigation/AndroidNavigationSurface";
import { AndroidNavigationAppearanceSection } from "./sections/AndroidNavigationAppearanceSection";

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

function query(container: HTMLElement, testID: string) {
  return container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
}

function choice(container: HTMLElement, label: string) {
  return [...container.querySelectorAll<HTMLButtonElement>("button")].find(
    (button) => button.textContent === label,
  );
}

it("switching the preference flips the rendered navigation live", async () => {
  preference.set("material");
  const screen = await mount(
    <>
      <AndroidNavigationAppearanceSection />
      <AndroidNavigationScaffold activeId="devices" onCompose={() => {}} onSelect={() => {}}>
        <div data-testid="route-content" />
      </AndroidNavigationScaffold>
    </>,
  );

  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  expect(choice(screen.container, "One UI")?.getAttribute("aria-pressed")).toBe("false");

  await act(async () => choice(screen.container, "One UI")?.click());

  expect(preference.get()).toBe("one-ui");
  expect(query(screen.container, "one-ui-navigation")).not.toBeNull();
  expect(query(screen.container, "material-navigation-bar")).toBeNull();
  expect(choice(screen.container, "One UI")?.getAttribute("aria-pressed")).toBe("true");

  await act(async () => choice(screen.container, "Material")?.click());

  expect(preference.get()).toBe("material");
  expect(query(screen.container, "material-navigation-bar")).not.toBeNull();
  expect(query(screen.container, "one-ui-navigation")).toBeNull();
  await screen.unmount();
});
