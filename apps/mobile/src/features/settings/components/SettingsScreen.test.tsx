/**
 * Settings pages on the iPhone Duo: no system header, the title as a plain
 * heading, Back and the page's search on the right-edge rail.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  hinge: true,
  back: vi.fn(),
  keyboard: { isVisible: false, height: 216 },
  region: false,
}));

vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: typeof env.keyboard) => number) => select(env.keyboard),
}));
vi.mock("react-native", () => ({
  Platform: { OS: "ios", isPad: false },
  View: ({
    children,
    testID,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
  }) => (
    <div data-testid={testID} style={style}>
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
    accessibilityLabel,
    onPress,
    style,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    onPress?: () => void;
    style?: object | ((state: { pressed: boolean }) => object);
  }) => {
    const resolved = typeof style === "function" ? style({ pressed: false }) : style;
    return (
      <button
        aria-label={accessibilityLabel}
        data-width={(resolved as { width?: number })?.width}
        data-height={(resolved as { height?: number })?.height}
        onClick={onPress}
      >
        {children}
      </button>
    );
  },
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
      React.useContext(SafeAreaInsetsContext) ?? { top: 32, bottom: 20, left: 0, right: 0 },
  };
});
vi.mock("@react-navigation/native", () => ({ useRoute: () => ({ name: "SettingsAppearance" }) }));
vi.mock("../../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({
    hasHinge: env.hinge,
    width: 393,
    height: 375,
    ...(env.region
      ? { reservedRegions: [{ kind: "occlusion", x: 337, y: 32, width: 56, height: 175 }] }
      : {}),
  }),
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
  AppBar: (props: { title?: string }) => <header data-appbar={props.title} />,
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
    numberOfLines,
    style,
  }: {
    children?: ReactNode;
    numberOfLines?: number;
    style?: object;
  }) => (
    <h1 data-number-of-lines={numberOfLines} data-style={JSON.stringify(style ?? null)}>
      {children}
    </h1>
  ),
}));
vi.mock("../../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    testID,
    style,
  }: {
    children?: ReactNode;
    testID?: string;
    style?: object;
  }) => (
    <div data-testid={testID} style={style}>
      {children}
    </div>
  ),
}));

import { SettingsScreen } from "./SettingsScreen";

// The react project compiles Platform.OS per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

afterEach(() => {
  env.hinge = true;
  env.back.mockReset();
  env.keyboard.isVisible = false;
  env.region = false;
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
    button: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    rerender: (next: ReactNode) => act(async () => root.render(next)),
    dispose: () => act(async () => root.unmount()),
  };
}

test("on the Duo the page has a heading and the rail, never the system header", async () => {
  const ui = await render(
    <SettingsScreen title="Appearance">
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    if (isAndroid) {
      // The Duo is an iPhone; Android keeps its header.
      expect(ui.container.querySelector("[data-appbar]")).not.toBeNull();
      expect(ui.rail()).toBeNull();
      return;
    }
    expect(ui.container.querySelector("[data-appbar]")).toBeNull();
    const heading = ui.container.querySelector("h1")!;
    expect(heading.textContent).toBe("Appearance");
    // Dynamic Type: the heading has no one-line cap and no fixed line height,
    // so it wraps and the bar grows instead of clipping at AX sizes.
    expect(heading.getAttribute("data-number-of-lines")).toBeNull();
    const headingStyle = JSON.parse(heading.getAttribute("data-style") ?? "null");
    expect(headingStyle.lineHeight).toBeUndefined();
    expect(headingStyle.minHeight).toBe(48);
    // One right reservation: the rail band, not a second safe-area padding.
    expect((heading.parentElement as HTMLElement).style.marginRight).toBe("56px");
    expect(
      (ui.container.querySelector("main")!.parentElement as HTMLElement).style.marginRight,
    ).toBe("56px");
    const labels = [...ui.rail()!.querySelectorAll("button")].map((b) =>
      b.getAttribute("aria-label"),
    );
    expect(labels).toEqual(["Back"]);
    act(() => ui.button("Back")!.click());
    expect(env.back).toHaveBeenCalledTimes(1);
    expect(ui.container.querySelector("main")!.textContent).toBe("Body");
  } finally {
    await ui.dispose();
  }
});

test("a searchable page puts Search on the rail and opens the field under the heading", async () => {
  if (isAndroid) return;
  const onChangeText = vi.fn();
  const page = (value: string) => (
    <SettingsScreen
      title="Open source licenses"
      search={{
        value,
        onChangeText,
        placeholder: "Search packages",
        accessibilityLabel: "Search open-source licenses",
        clearAccessibilityLabel: "Clear package search",
      }}
    >
      <p>List</p>
    </SettingsScreen>
  );
  const ui = await render(page(""));
  try {
    expect(ui.container.querySelector("input")).toBeNull();
    await act(async () => ui.button("Search open-source licenses")!.click());
    expect(
      ui.container.querySelector('input[aria-label="Search open-source licenses"]'),
    ).not.toBeNull();
    env.keyboard.isVisible = true;
    await ui.rerender(page("effect"));
    const rail = ui.rail()!;
    const clear = ui.button("Clear package search")!;
    expect(clear.closest("[data-scroll]")).not.toBeNull();
    expect([clear.dataset.width, clear.dataset.height]).toEqual(["44", "44"]);
    expect([rail.style.top, rail.style.left, rail.style.height]).toEqual(["0px", "337px", "375px"]);
    // The 1 pt glass border is inside the panel. Clear must scroll fully above the keyboard.
    const height = 375;
    const top = 1 + Number.parseFloat(rail.style.paddingTop);
    const bottom = height - 1 - Number.parseFloat(rail.style.paddingBottom);
    expect(top).toBe(32);
    expect(bottom).toBe(height - env.keyboard.height);
    expect(bottom - top).toBeGreaterThanOrEqual(Number(clear.dataset.height));
    env.keyboard.isVisible = false;
    await ui.rerender(page("effect"));
    expect(ui.rail()!.style.paddingBottom).toBe("19px");
    // Closing the field clears the query.
    await act(async () => ui.button("Clear package search")!.click());
    expect(onChangeText).toHaveBeenLastCalledWith("");
    expect(ui.container.querySelector("input")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("the Duo content and rail resolve the same keyboard viewport", async () => {
  if (isAndroid) return;
  // An occlusion over the band leaves it usable without the keyboard; with the
  // keyboard up the rail relocates, so the content must reserve the moved panel.
  env.region = true;
  const page = (value: string) => (
    <SettingsScreen
      title="Open source licenses"
      search={{ value, onChangeText: () => {}, placeholder: "Search packages" }}
    >
      <p>List</p>
    </SettingsScreen>
  );
  const ui = await render(page(""));
  try {
    await act(async () => ui.button("Search packages")!.click());
    const reservation = () =>
      (ui.container.querySelector("h1")!.parentElement as HTMLElement).style.marginRight;
    expect(reservation()).toBe("56px");
    env.keyboard.isVisible = true;
    await ui.rerender(page(""));
    expect(ui.rail()!.style.left).toBe("281px");
    expect(reservation()).toBe("112px");
    env.keyboard.isVisible = false;
    await ui.rerender(page(""));
    expect(reservation()).toBe("56px");
  } finally {
    await ui.dispose();
  }
});

test("the Duo rail is one flush 56 pt column with the spec's rects, actions in order", async () => {
  if (isAndroid) return;
  const onRefresh = vi.fn();
  const ui = await render(
    <SettingsScreen
      title="Appearance"
      search={{ value: "", onChangeText: () => {}, placeholder: "Search" }}
      actions={[{ accessibilityLabel: "Save", icon: "checkmark", onPress: () => {} }]}
      refresh={{ accessibilityLabel: "Refresh", onPress: onRefresh }}
      trailing={<button aria-label="Trailing" />}
    >
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    const rail = ui.rail()!;
    expect(rail.style.position).toBe("absolute");
    expect(rail.style.top).toBe("0px");
    expect(rail.style.left).toBe("337px");
    expect(rail.style.height).toBe("375px");
    expect(rail.style.width).toBe("56px");
    expect(rail.style.borderRadius).toBe("0px");
    expect(rail.style.paddingTop).toBe("31px");
    expect(rail.style.paddingBottom).toBe("19px");
    expect(rail.style.paddingRight).toBe("0px");
    const buttons = [...rail.querySelectorAll("button")];
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual([
      "Back",
      "Search",
      "Save",
      "Refresh",
      "Trailing",
    ]);
    for (const button of buttons.slice(0, 4)) {
      expect([button.dataset.width, button.dataset.height]).toEqual(["44", "44"]);
    }
    const divider = [...rail.querySelectorAll<HTMLElement>("div")].find(
      (element) => element.style.height === "1px",
    )!;
    expect(divider.style.width).toBe("24px");
    act(() => ui.button("Refresh")!.click());
    expect(onRefresh).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

test("off the Duo the page keeps its system header", async () => {
  env.hinge = false;
  const ui = await render(
    <SettingsScreen title="Appearance">
      <p>Body</p>
    </SettingsScreen>,
  );
  try {
    expect(ui.container.querySelector('[data-appbar="Appearance"]')).not.toBeNull();
    expect(ui.rail()).toBeNull();
  } finally {
    await ui.dispose();
  }
});
