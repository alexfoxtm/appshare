// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({ OS: "android" as "android" | "ios" }));
const layout = vi.hoisted(() => ({ fontScale: 1 }));

const preferences = vi.hoisted(() => ({
  isReady: true,
  preferencesLoadState: { status: "idle", canRetry: false },
  retryPreferencesLoad: vi.fn(),
  preferencesSaveState: { status: "idle", canRetry: false },
  retryPreferencesSave: vi.fn(),
  appearance: { terminalFontSize: 14, isTerminalFontSizeCustom: false },
  setTerminalFontSize: vi.fn(),
}));

vi.mock("./appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ ...preferences }),
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    accessibilityLiveRegion,
  }: {
    children: ReactNode;
    accessibilityRole: string;
    accessibilityLiveRegion: "polite";
  }) => (
    <span role={accessibilityRole} aria-live={accessibilityLiveRegion}>
      {children}
    </span>
  ),
}));

vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    fullWidth,
    onPress,
  }: {
    label: string;
    fullWidth?: boolean;
    onPress: () => void;
  }) => (
    <button type="button" data-full-width={String(Boolean(fullWidth))} onClick={onPress}>
      {label}
    </button>
  ),
}));

vi.mock("react-native", () => ({
  Platform: native,
  useWindowDimensions: () => ({ fontScale: layout.fontScale, width: 390, height: 844 }),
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
  SettingsScreen: ({ title, children }: { title?: string; children?: ReactNode }) => (
    <div>
      {title}
      {children}
    </div>
  ),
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
  ThemeAppearanceSection: () => <div>Theme section</div>,
}));
vi.mock("./appearance/sections/TextAppearanceSection", () => ({
  TextAppearanceSection: () => <div>Text section</div>,
  MonospaceFontRow: () => <div>Monospace font</div>,
}));
vi.mock("./appearance/sections/MirrorAppearanceSection", () => ({
  MirrorAppearanceSection: () => <div>Mirror section</div>,
}));
// The Terminal section stays real so losing a row from it fails here.
vi.mock("./components/SettingsSwitchRow", () => ({
  SettingsSwitchRow: ({ label }: { label: string }) => <span>{label}</span>,
}));
vi.mock("./appearance/components/AppearancePreviews", () => ({
  AppearancePreviewSeparator: () => null,
  TerminalAppearancePreview: () => null,
}));
vi.mock("./appearance/components/FontSizeSliderRow", () => ({
  FontSizeSliderRow: () => null,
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
  preferences.isReady = false;
  const screen = await mount();
  expect(screen.container.textContent).toContain("Loading settings…");
  expect(screen.container.querySelector("button")).toBeNull();
  expect(
    screen.container.querySelectorAll('[data-testid="android-navigation-section"]'),
  ).toHaveLength(1);

  native.OS = "ios";
  preferences.isReady = true;
  await screen.renderAgain();
  expect(screen.container.textContent).not.toContain("Loading settings…");
  expect(
    screen.container.querySelectorAll('[data-testid="android-navigation-section"]'),
  ).toHaveLength(0);
  await screen.unmount();
});

it("offers retry for a failed save and clears the notice when the save recovers", async () => {
  const screen = await mount();
  preferences.preferencesSaveState = { status: "failed", canRetry: true };
  await screen.renderAgain();
  expect(screen.container.querySelector('[role="alert"]')?.textContent).toBe(
    "Couldn't save settings.",
  );
  expect(screen.container.textContent).toContain("AppShare Network");
  expect(screen.container.textContent).toContain("Open source licenses");
  const retry = screen.container.querySelector("button");
  expect(retry?.textContent).toBe("Try again");
  expect(retry?.getAttribute("data-full-width")).toBe("false");
  // At accessibility text sizes the button takes its own line: beside the
  // message it would run off a phone's edge.
  layout.fontScale = 1.5;
  await screen.renderAgain();
  expect(screen.container.querySelector("button")?.getAttribute("data-full-width")).toBe("true");
  layout.fontScale = 1;
  await screen.renderAgain();
  await act(async () => retry?.click());
  expect(preferences.retryPreferencesSave).toHaveBeenCalledTimes(1);

  preferences.preferencesSaveState = { status: "saving", canRetry: false };
  await screen.renderAgain();
  expect(screen.container.querySelector("button")).toBeNull();
  preferences.preferencesSaveState = { status: "idle", canRetry: false };
  await screen.renderAgain();
  expect(screen.container.querySelector('[role="alert"]')).toBeNull();
  await screen.unmount();
});

it("retries a failed initial read and clears the alert once settings are usable", async () => {
  preferences.isReady = false;
  preferences.retryPreferencesSave.mockClear();
  preferences.preferencesLoadState = { status: "failed", canRetry: false };
  const screen = await mount();
  expect(screen.container.querySelector('[role="alert"][aria-live="polite"]')?.textContent).toBe(
    "Couldn't load settings.",
  );
  expect(screen.container.textContent).not.toContain("Loading settings…");
  expect(screen.container.textContent).toContain("AppShare Network");
  expect(screen.container.querySelector("button")).toBeNull();

  preferences.preferencesLoadState = { status: "failed", canRetry: true };
  await screen.renderAgain();
  const retry = screen.container.querySelector("button");
  expect(retry?.textContent).toBe("Reload settings");
  await act(async () => retry?.click());
  expect(preferences.retryPreferencesLoad).toHaveBeenCalledTimes(1);
  expect(preferences.retryPreferencesSave).not.toHaveBeenCalled();

  preferences.preferencesLoadState = { status: "loading", canRetry: false };
  await screen.renderAgain();
  expect(screen.container.textContent).toContain("Loading settings…");
  expect(screen.container.querySelector("button")).toBeNull();
  expect(screen.container.querySelector('[role="alert"]')).toBeNull();

  // A confirmed save can supply a snapshot even if the read failed again.
  preferences.preferencesLoadState = { status: "failed", canRetry: true };
  preferences.isReady = true;
  await screen.renderAgain();
  expect(screen.container.querySelector('[role="alert"]')).toBeNull();
  expect(screen.container.textContent).not.toContain("Loading settings…");
  preferences.preferencesLoadState = { status: "idle", canRetry: false };
  await screen.unmount();
});

it("reads the page title and every group in the designed order", async () => {
  native.OS = "android";
  preferences.isReady = true;
  preferences.preferencesSaveState = { status: "idle", canRetry: false };
  preferences.preferencesLoadState = { status: "idle", canRetry: false };
  const screen = await mount();
  try {
    const text = screen.container.textContent ?? "";
    const order = [
      "Settings",
      "AppShare Network",
      "Theme section",
      "Text section",
      "Terminal",
      "Mirror section",
      "About",
    ];
    const positions = order.map((part) => text.indexOf(part));
    expect(positions).not.toContain(-1);
    expect(positions).toEqual([...positions].sort((a, b) => a - b));
  } finally {
    await screen.unmount();
  }
});

it("keeps the Monospace font row in the Terminal section", async () => {
  native.OS = "android";
  preferences.isReady = true;
  const screen = await mount();
  try {
    expect(screen.container.textContent).toContain("Monospace font");
  } finally {
    await screen.unmount();
  }
});
