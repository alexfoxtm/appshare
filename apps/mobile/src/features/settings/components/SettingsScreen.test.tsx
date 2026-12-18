/**
 * Settings pages keep the system header on the iPhone Duo as everywhere else:
 * UIKit stands its bar on the edge, and the page draws no rail of its own.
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

test("every page keeps its system header, the Duo included, with no rail of its own", async () => {
  for (const hinge of [true, false]) {
    env.hinge = hinge;
    const ui = await render(
      <SettingsScreen title="Appearance">
        <p>Body</p>
      </SettingsScreen>,
    );
    try {
      expect(
        ui.container.querySelector('[data-appbar="Appearance"]'),
        `hinge=${hinge}`,
      ).not.toBeNull();
      expect(ui.rail(), `hinge=${hinge}`).toBeNull();
    } finally {
      await ui.dispose();
    }
  }
});
