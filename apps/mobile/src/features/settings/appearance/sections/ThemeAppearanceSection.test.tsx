// @vitest-environment jsdom

/**
 * The Color scheme row offers System, Light and Dark, marks the persisted
 * themeMode (not the resolved appearance), and every pick - including the
 * return to System - reaches setThemeMode.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { MobileThemeMode } from "../../../../lib/mobileTheme";

const preferences = vi.hoisted(() => ({
  themeMode: "system" as MobileThemeMode,
  themeAppearance: "dark" as "light" | "dark",
  setThemeMode: vi.fn((_: MobileThemeMode) => {}),
}));

vi.mock("react-native", () => ({
  Pressable: ({
    children,
    onPress,
    disabled,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
  }: {
    children?: ReactNode;
    onPress?: () => void;
    disabled?: boolean;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
  }) => (
    <button
      type="button"
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-checked={accessibilityState?.checked}
      disabled={disabled ?? accessibilityState?.disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
  View: ({
    children,
    accessibilityRole,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
  }) => <div role={accessibilityRole}>{children}</div>,
}));

vi.mock("uniwind", () => ({
  ScopedTheme: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ScopedVariables: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("../../../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));

vi.mock("../../../../components/ui/ListChoiceRow", () => ({
  ListChoiceRow: () => null,
}));

vi.mock("../../components/SettingsSection", () => ({
  SettingsSection: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("../AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    isReady: true,
    setThemeIdForBothAppearances: () => {},
    setThemeMode: preferences.setThemeMode,
    systemColorsActive: false,
    systemColorsAvailable: false,
    themeAppearance: preferences.themeAppearance,
    themeMode: preferences.themeMode,
    themeVariablesByAppearance: { light: {}, dark: {} },
  }),
}));

import { ThemeAppearanceSection } from "./ThemeAppearanceSection";

async function mount() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  await act(async () => root.render(<ThemeAppearanceSection />));
  return {
    container,
    radios: () =>
      [...container.querySelectorAll('[role="radio"]')] as Array<HTMLButtonElement>,
    radio: (label: string) =>
      container.querySelector<HTMLButtonElement>(`[role="radio"][aria-label="${label}"]`),
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("offers System, Light and Dark as the color-scheme radios", async () => {
  const screen = await mount();
  try {
    expect(screen.radios().map((radio) => radio.getAttribute("aria-label"))).toEqual([
      "System appearance",
      "Light appearance",
      "Dark appearance",
    ]);
  } finally {
    await screen.dispose();
  }
});

it("marks System when the persisted mode is system, even on a dark screen", async () => {
  preferences.themeMode = "system";
  preferences.themeAppearance = "dark";
  const screen = await mount();
  try {
    expect(screen.radio("System appearance")?.getAttribute("aria-checked")).toBe("true");
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("false");
    expect(screen.radio("Dark appearance")?.getAttribute("aria-checked")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

it("marks Light (not the resolved dark screen) when the persisted mode is light", async () => {
  preferences.themeMode = "light";
  preferences.themeAppearance = "dark";
  const screen = await mount();
  try {
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("true");
    expect(screen.radio("System appearance")?.getAttribute("aria-checked")).toBe("false");
    expect(screen.radio("Dark appearance")?.getAttribute("aria-checked")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

it("marks Dark when the persisted mode is dark", async () => {
  preferences.themeMode = "dark";
  preferences.themeAppearance = "dark";
  const screen = await mount();
  try {
    expect(screen.radio("Dark appearance")?.getAttribute("aria-checked")).toBe("true");
    expect(screen.radio("System appearance")?.getAttribute("aria-checked")).toBe("false");
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

it("restores automatic appearance: picking System calls setThemeMode('system')", async () => {
  preferences.themeMode = "dark";
  preferences.themeAppearance = "dark";
  preferences.setThemeMode.mockClear();
  const screen = await mount();
  try {
    await act(async () => screen.radio("System appearance")?.click());
    expect(preferences.setThemeMode).toHaveBeenCalledTimes(1);
    expect(preferences.setThemeMode).toHaveBeenCalledWith("system");

    await act(async () => screen.radio("Light appearance")?.click());
    expect(preferences.setThemeMode).toHaveBeenCalledWith("light");

    await act(async () => screen.radio("Dark appearance")?.click());
    expect(preferences.setThemeMode).toHaveBeenCalledWith("dark");
    expect(preferences.setThemeMode).toHaveBeenCalledTimes(3);
  } finally {
    await screen.dispose();
  }
});
