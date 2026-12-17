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
  fontScale: 1,
  themeMode: "system" as MobileThemeMode,
  themeAppearance: "dark" as "light" | "dark",
  setThemeMode: vi.fn((_: MobileThemeMode) => {}),
}));

type LayoutHandler = (event: { nativeEvent: { layout: { width: number } } }) => void;

const layout = vi.hoisted(() => ({
  group: undefined as LayoutHandler | undefined,
  label: undefined as LayoutHandler | undefined,
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
  useWindowDimensions: () => ({ fontScale: preferences.fontScale }),
  Pressable: ({
    children,
    className,
    onPress,
    disabled,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
  }: {
    children?: ReactNode;
    className?: string;
    onPress?: () => void;
    disabled?: boolean;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
  }) => (
    <button
      className={className}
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
    accessibilityLabel,
    onLayout,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    onLayout?: LayoutHandler;
  }) => {
    if (onLayout) layout.group = onLayout;
    return (
      <div role={accessibilityRole} aria-label={accessibilityLabel}>
        {children}
      </div>
    );
  },
}));

vi.mock("uniwind", () => ({
  ScopedTheme: ({ children, theme }: { children?: ReactNode; theme: string }) => (
    <div data-theme={theme}>{children}</div>
  ),
  ScopedVariables: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));

vi.mock("../../../../components/ui/AppText", () => ({
  AppText: ({ children, onLayout }: { children?: ReactNode; onLayout?: LayoutHandler }) => {
    if (onLayout) layout.label = onLayout;
    return <span>{children}</span>;
  },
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

async function mount(fontScale = 1) {
  preferences.fontScale = fontScale;
  layout.group = undefined;
  layout.label = undefined;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  await act(async () => root.render(<ThemeAppearanceSection />));
  return {
    container,
    async measure(group: number, label: number) {
      await act(async () => {
        layout.group?.({ nativeEvent: { layout: { width: group } } });
        layout.label?.({ nativeEvent: { layout: { width: label } } });
      });
    },
    radios: () => [...container.querySelectorAll('[role="radio"]')] as Array<HTMLButtonElement>,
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
    expect(screen.container.querySelector('[role="radiogroup"]')?.getAttribute("aria-label")).toBe(
      "Color scheme",
    );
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

it("keeps System split while only the persisted Dark mode is checked", async () => {
  preferences.themeMode = "dark";
  preferences.themeAppearance = "dark";
  const screen = await mount();
  try {
    expect(
      screen
        .radios()
        .map((radio) =>
          Array.from(radio.querySelectorAll("[data-theme]"), (pane) =>
            pane.getAttribute("data-theme"),
          ),
        ),
    ).toEqual([["light", "dark"], ["light"], ["dark"]]);
    expect(screen.radio("Dark appearance")?.getAttribute("aria-checked")).toBe("true");
    expect(screen.radio("System appearance")?.getAttribute("aria-checked")).toBe("false");
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

it("gives long translations full rows until all three choices fit in the pane", async () => {
  preferences.themeMode = "light";
  const screen = await mount();
  try {
    await screen.measure(300, 60);
    expect(screen.radios().every((radio) => radio.classList.contains("flex-1"))).toBe(true);
    await screen.measure(300, 110);
    expect(screen.radios().every((radio) => radio.classList.contains("w-full"))).toBe(true);
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("true");
    await screen.measure(480, 110);
    expect(screen.radios().every((radio) => radio.classList.contains("flex-1"))).toBe(true);
    expect(screen.radio("Light appearance")?.getAttribute("aria-checked")).toBe("true");
  } finally {
    await screen.dispose();
  }
});

it("keeps full-width rows at accessibility sizes and allows a return to System", async () => {
  preferences.themeMode = "dark";
  preferences.themeAppearance = "dark";
  preferences.setThemeMode.mockClear();
  const screen = await mount(1.5);
  try {
    await screen.measure(600, 90);
    expect(screen.radios().every((radio) => radio.classList.contains("w-full"))).toBe(true);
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
