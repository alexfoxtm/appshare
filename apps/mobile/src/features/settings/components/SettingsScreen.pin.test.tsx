/**
 * Screen-level regression pin for Settings pages: one stable shell in every state: the title is
 * a header with rows under it, the Duo rail holds exactly the exit plus the declared actions in
 * order (disabled, never removed), the rail is one toolbar named "Screen controls", and no
 * centered-modal surface is drawn. The rail pins skip under the Android transform.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({ hinge: true, back: vi.fn() }));

const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

vi.mock("react-native-keyboard-controller", () => ({ useKeyboardState: () => 0 }));
vi.mock("react-native", () => ({
  Platform: {
    OS: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as
      | "android"
      | "ios",
    isPad: false,
  },
  View: ({
    children,
    testID,
    style,
    accessibilityRole,
    accessibilityLabel,
    accessibilityViewIsModal,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityViewIsModal?: boolean;
  }) => (
    <div
      data-testid={testID}
      style={style}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-view-is-modal={accessibilityViewIsModal ? "true" : undefined}
    >
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll="true">{children}</div>,
  TextInput: ({
    accessibilityLabel,
    value,
    onChangeText,
  }: {
    accessibilityLabel?: string;
    value?: string;
    onChangeText?: (text: string) => void;
  }) => (
    <input
      aria-label={accessibilityLabel}
      value={value}
      onChange={(event) => onChangeText?.(event.currentTarget.value)}
    />
  ),
  Pressable: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("react-native-safe-area-context", async () => {
  const React = await import("react");
  return {
    SafeAreaInsetsContext: React.createContext(null),
    useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: 0 }),
  };
});
vi.mock("@react-navigation/native", () => ({ useRoute: () => ({ name: "SettingsAppearance" }) }));
vi.mock("../../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({ hasHinge: env.hinge }),
  useDeviceType: () => (env.hinge ? "duo-unfolded" : "phone"),
}));
vi.mock("../../layout/workspace/WorkspaceTabsContext", () => ({
  useWorkspaceTabControls: () => null,
}));
vi.mock("../../layout/workspace/useSystemWorkspaceTabBar", () => ({
  useCompactWorkspaceTabs: () => false,
}));
vi.mock("../useSettingsPageBack", () => ({ useSettingsPageBack: () => env.back }));
vi.mock("../../../components/ui/AppBar", () => ({
  AppBar: (props: { title?: string; onBack?: () => void }) => (
    <header data-appbar={props.title}>
      {props.onBack ? <button aria-label="Back" onClick={props.onBack} /> : null}
    </header>
  ),
}));
vi.mock("../../../components/ui/ScreenContent", () => ({
  ScreenContent: ({ children }: { children?: ReactNode }) => <main>{children}</main>,
}));
vi.mock("../../../components/ui/ScreenScrollView", async () => {
  const { createContext } = await import("react");
  return {
    ScreenScrollViewBottomInset: createContext(0),
    ScreenScrollViewSurface: createContext<string | undefined>(undefined),
  };
});
vi.mock("../../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
  }) => <h1 role={accessibilityRole}>{children}</h1>,
}));
vi.mock("../../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children, testID }: { children?: ReactNode; testID?: string }) => (
    <div data-testid={testID}>{children}</div>
  ),
}));

import { SettingsScreen } from "./SettingsScreen";

afterEach(() => {
  env.hinge = true;
  env.back.mockReset();
  vi.unstubAllGlobals();
});

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => root.render(node));
  return {
    container,
    rail: () => container.querySelector<HTMLElement>('[data-testid="settings-duo-rail"]'),
    railButtons: () =>
      [
        ...(container
          .querySelector('[data-testid="settings-duo-rail"]')
          ?.querySelectorAll("button") ?? []),
      ] as HTMLButtonElement[],
    button: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    dispose: () => act(async () => root.unmount()),
  };
}

const duoOnly = it.skipIf(isAndroid);

it("draws exactly one exit and never a modal surface", async () => {
  const ui = await render(
    <SettingsScreen title="Appearance">
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    // One way out on every platform: the Duo rail on iOS, the bar elsewhere.
    const exits = ui.container.querySelectorAll('button[aria-label="Back"]');
    expect(exits).toHaveLength(1);
    expect((exits[0] as HTMLButtonElement).disabled).toBe(false);
    // No centered-modal trap: nothing claims to be a dialog or a modal view.
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
    expect(ui.container.querySelector('[aria-modal="true"]')).toBeNull();
    expect(ui.container.querySelector('[data-view-is-modal="true"]')).toBeNull();
    act(() => (exits[0] as HTMLButtonElement).click());
    expect(env.back).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

duoOnly("keeps every declared action, disabled ones included, in order", async () => {
  const save = vi.fn();
  const refresh = vi.fn();
  const sync = vi.fn();

  // Each declared action draws once, in order; disabled and loading actions
  // stay drawn, disabled, and do nothing.
  const busy = await render(
    <SettingsScreen
      title="Appearance"
      actions={[
        { accessibilityLabel: "Save", icon: "checkmark", onPress: save },
        {
          accessibilityLabel: "Refresh",
          icon: "arrow.clockwise",
          disabled: true,
          onPress: refresh,
        },
        {
          accessibilityLabel: "Sync",
          icon: "arrow.triangle.2.circlepath",
          loading: true,
          onPress: sync,
        },
      ]}
    >
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    expect(busy.railButtons().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Back",
      "Save",
      "Refresh",
      "Sync",
    ]);
    expect(busy.button("Save")!.disabled).toBe(false);
    expect(busy.button("Refresh")!.disabled).toBe(true);
    expect(busy.button("Sync")!.disabled).toBe(true);
    act(() => {
      busy.button("Refresh")!.click();
      busy.button("Sync")!.click();
    });
    expect(refresh).not.toHaveBeenCalled();
    expect(sync).not.toHaveBeenCalled();
    act(() => busy.button("Save")!.click());
    expect(save).toHaveBeenCalledTimes(1);
  } finally {
    await busy.dispose();
  }
});

duoOnly("names the title and every rail control", async () => {
  const ui = await render(
    <SettingsScreen
      title="Appearance"
      actions={[{ accessibilityLabel: "Save", icon: "checkmark", onPress: () => {} }]}
    >
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    // Title: a heading with the exact title, and the rows under it.
    const heading = ui.container.querySelector("h1")!;
    expect(heading.getAttribute("role")).toBe("header");
    expect(heading.textContent).toBe("Appearance");
    expect(ui.container.querySelector("main")!.textContent).toBe("Body");

    // The rail is one toolbar; each control is a button with its own name.
    const toolbar = ui.container.querySelector('[role="toolbar"]')!;
    expect(toolbar.getAttribute("aria-label")).toBe("Screen controls");
    const controls = [...toolbar.querySelectorAll("button")];
    expect(controls.map((button) => button.getAttribute("role"))).toEqual(["button", "button"]);
    expect(controls.map((button) => button.getAttribute("aria-label"))).toEqual(["Back", "Save"]);
  } finally {
    await ui.dispose();
  }
});
