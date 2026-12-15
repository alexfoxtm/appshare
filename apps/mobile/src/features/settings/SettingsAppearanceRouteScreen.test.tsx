// @vitest-environment jsdom

/** The Navigation section is mounted on Android only, from the Appearance route. */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({ OS: "android" as "android" | "ios" }));

vi.mock("react-native", () => ({
  Platform: native,
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));

vi.mock("uniwind", () => ({
  useCSSVariable: () => [undefined, undefined],
}));

vi.mock("../navigation/useNavigationContentClearance", () => ({
  useNavigationContentClearance: () => 0,
}));

vi.mock("expo-application", () => ({
  nativeApplicationVersion: "1.0.0",
  nativeBuildVersion: "1",
}));

vi.mock("../../components/ui/ListRowLayout", () => ({
  ListRowLayout: ({ label }: { label: string }) => <span>{label}</span>,
}));

vi.mock("./components/SettingsRow", () => ({
  SettingsRow: ({ label }: { label: string }) => <span>{label}</span>,
}));

vi.mock("./components/SettingsScreen", () => ({
  SettingsScreen: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("./components/SettingsSection", () => ({
  SettingsSection: ({ title, children }: { title?: string; children?: ReactNode }) => (
    <section>
      {title}
      {children}
    </section>
  ),
}));

vi.mock("./appearance/components/AppearanceScrollView", () => ({
  AppearanceScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("./appearance/sections/ThemeAppearanceSection", () => ({
  ThemeAppearanceSection: () => null,
}));
vi.mock("./appearance/sections/TextAppearanceSection", () => ({
  TextAppearanceSection: () => null,
}));
vi.mock("./appearance/sections/TerminalAppearanceSection", () => ({
  TerminalAppearanceSection: () => null,
}));
vi.mock("./appearance/sections/MirrorAppearanceSection", () => ({
  MirrorAppearanceSection: () => null,
}));
vi.mock("./appearance/sections/AndroidNavigationAppearanceSection", () => ({
  AndroidNavigationAppearanceSection: () => <div data-testid="android-navigation-section" />,
}));

import { SettingsAppearanceRouteScreen } from "./SettingsAppearanceRouteScreen";

async function mount() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(<SettingsAppearanceRouteScreen />));
  return {
    container,
    async renderAgain() {
      await act(async () => root.render(<SettingsAppearanceRouteScreen />));
    },
    async unmount() {
      await act(async () => root.unmount());
    },
  };
}

it("mounts exactly one Navigation appearance section on Android only", async () => {
  native.OS = "android";
  const screen = await mount();
  expect(
    screen.container.querySelectorAll('[data-testid="android-navigation-section"]'),
  ).toHaveLength(1);

  native.OS = "ios";
  await screen.renderAgain();
  expect(
    screen.container.querySelectorAll('[data-testid="android-navigation-section"]'),
  ).toHaveLength(0);
  await screen.unmount();
});
