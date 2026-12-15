/**
 * Screen-level regression pin for Settings pages.
 *
 * A Settings page has one stable shell in every state:
 *
 * 1. Title and primary rows — the title is a heading (role header) and the
 *    page's rows render in the content region under it.
 * 2. One primary action per state — the Duo rail holds exactly the exit plus
 *    the actions that state declares, in order. Adding, dropping or reordering
 *    one fails the pin.
 * 3. Disabled, never removed — an action that is disabled or loading stays on
 *    the rail as the same labelled control, disabled, and refuses presses.
 * 4. A11y roles and labels of the key controls — the rail is one toolbar named
 *    "Screen controls", every rail item is a button with its accessible name,
 *    and the title is a header.
 * 5. No centered-modal trap — the page draws no dialog/aria-modal surface and
 *    the exit is present and enabled in every non-busy state.
 *
 * Already pinned elsewhere, so not repeated here (skipped):
 * - Dynamic Type: the Duo heading wraps and grows instead of clipping
 *   (`SettingsScreen.test.tsx`).
 * - Search open/clear and the field's label (`SettingsScreen.test.tsx`).
 * - Off the Duo the page keeps its system header (`SettingsScreen.test.tsx`).
 * - The Duo sheet's Close rail button (`components/ui/Sheet.test.tsx`).
 * - The AppShare Network state/action matrix
 *   (`features/settings/appshare-network/SettingsAppShareNetworkRouteScreen.test.tsx`).
 *
 * The exit/never-a-modal pin runs on both platform transforms. The Duo rail
 * exists only on the iPhone Duo (iOS), so the rail pins skip under the Android
 * transform; the Android page contract is already pinned above.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({ hinge: true, back: vi.fn() }));

const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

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
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div
      data-testid={testID}
      style={style}
      role={accessibilityRole}
      aria-label={accessibilityLabel}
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
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: 0 }),
}));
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
    // No centered-modal trap: nothing claims to be a dialog.
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
    expect(ui.container.querySelector('[aria-modal="true"]')).toBeNull();
    act(() => (exits[0] as HTMLButtonElement).click());
    expect(env.back).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

duoOnly("keeps one exit plus exactly the state's actions, disabled ones included", async () => {
  const save = vi.fn();
  const refresh = vi.fn();
  const sync = vi.fn();

  // State A: a plain page has the exit and nothing else.
  const plain = await render(
    <SettingsScreen title="Appearance">
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    expect(plain.railButtons().map((button) => button.getAttribute("aria-label"))).toEqual([
      "Back",
    ]);
    expect(plain.button("Back")!.disabled).toBe(false);
    act(() => plain.button("Back")!.click());
    expect(env.back).toHaveBeenCalledTimes(1);
  } finally {
    await plain.dispose();
  }

  // State B: each declared action draws once, in order; disabled and loading
  // actions stay drawn, disabled, and do nothing.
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
