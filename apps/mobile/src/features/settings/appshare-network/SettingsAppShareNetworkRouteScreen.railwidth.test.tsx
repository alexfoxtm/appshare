/**
 * The AppShare Network page on the iPhone Duo: the real SettingsScreen and
 * Duo page around the real Network route, proving its cards end at the one
 * right-edge rail instead of charging the right safe area a second time in
 * the body the rail already narrowed.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  width: 951,
  height: 669,
  safe: { top: 60, bottom: 34, left: 0, right: 84 },
  hinge: true,
  barRight: 0 as number | undefined,
  android: process.env.T3_MOBILE_TEST_PLATFORM === "android",
}));

// The react project compiles `Platform.OS` to a literal for the test platform
// (babel-preset-expo's define plugin inlines it in production mode), so a
// runtime mock can never make the Android transform take the iOS Duo path.
// The Duo rail is an iPhone feature; on Android the page keeps the plain
// window inset even when the metrics claim a hinge.
const isAndroid = env.android;

vi.mock("react-native", () => ({
  AccessibilityInfo: { announceForAccessibility: () => {} },
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove: () => {} }),
  },
  Platform: { OS: env.android ? "android" : "ios", isPad: false },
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
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  TextInput: () => null,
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

vi.mock("expo-network", () => ({
  addNetworkStateListener: () => ({ remove: () => {} }),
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

vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: { isVisible: boolean; height: number }) => number) =>
    select({ isVisible: false, height: 0 }),
}));

vi.mock("@react-navigation/native", () => ({
  useRoute: () => ({ name: "SettingsAppShareNetwork" }),
  useFocusEffect: () => {},
}));

vi.mock("../../navigation/useNavigationContentClearance", () => ({
  useNavigationContentClearance: () => 0,
}));

vi.mock("../../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({
    hasHinge: env.hinge,
    width: env.width,
    height: env.height,
    ...(env.barRight === undefined
      ? {}
      : { rightBarInsets: { top: env.safe.top, right: env.barRight, bottom: 0, left: 0 } }),
  }),
  useDeviceType: () => (env.hinge ? "duo-unfolded" : "phone"),
}));

vi.mock("../../layout/workspace/WorkspaceTabsContext", () => ({
  useWorkspaceTabControls: () => null,
}));
vi.mock("../../layout/workspace/useSystemWorkspaceTabBar", () => ({
  useCompactWorkspaceTabs: () => false,
}));
vi.mock("../useSettingsPageBack", () => ({ useSettingsPageBack: () => () => {} }));

vi.mock("../../../components/ui/AppBar", () => ({
  AppBar: ({ title }: { title?: string }) => <header data-appbar={title} />,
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

vi.mock("../../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));

vi.mock("../../../components/ui/ScreenScrollView", async () => {
  const { createContext } = await import("react");
  return {
    ScreenScrollViewBottomInset: createContext(0),
    ScreenScrollViewSurface: createContext<string | undefined>(undefined),
    ScreenScrollView: ({
      children,
      contentContainerStyle,
    }: {
      children?: ReactNode;
      contentContainerStyle?: { paddingRight?: number };
    }) => (
      <div data-scroll="true" data-pad-right={contentContainerStyle?.paddingRight}>
        {children}
      </div>
    ),
  };
});

vi.mock("../../../components/ui/AppActivityIndicator", () => ({
  AppActivityIndicator: () => null,
}));
vi.mock("../../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button type="button" onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../../components/ui/ListRowLayout", () => ({
  ListRowLayout: ({ label }: { label: string }) => <span data-label>{label}</span>,
}));
vi.mock("../../../components/ui/RowPressable", () => ({
  RowPressable: ({ children, onPress }: { children?: ReactNode; onPress: () => void }) => (
    <button type="button" onClick={onPress}>
      {children}
    </button>
  ),
}));

vi.mock("./useAppShareNetworkManagement", () => ({
  useAppShareNetworkManagement: () => ({
    isAvailable: () => true,
    readStatus: () => new Promise(() => {}),
  }),
}));

import { SafeAreaInsetsContext } from "react-native-safe-area-context";

import { SettingsAppShareNetworkRouteScreen } from "./SettingsAppShareNetworkRouteScreen";

async function render(node: ReactNode) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  // The window's safe area as the device reports it; the Duo page narrows it.
  await act(async () =>
    root.render(<SafeAreaInsetsContext value={env.safe}>{node}</SafeAreaInsetsContext>),
  );
  return {
    container,
    rail: () => container.querySelector<HTMLElement>('[data-testid="settings-duo-rail"]'),
    dispose: () => act(async () => root.unmount()),
  };
}

/**
 * The right edge of the page's content cards, from the rendered boxes: owner
 * width minus the body's right reservation minus the content's own padding.
 */
function cardRight(container: HTMLElement) {
  const scroll = container.querySelector<HTMLElement>('[data-scroll="true"]')!;
  let body = scroll.parentElement as HTMLElement | null;
  while (body && !body.style.marginRight) body = body.parentElement as HTMLElement | null;
  const reserved = Number.parseFloat(body?.style.marginRight || "0");
  const padding = Number(scroll.dataset.padRight ?? 0);
  return { reserved, padding, edge: env.width - reserved - padding };
}

test("Network cards end at the single Duo rail, never at the rail plus the right inset", async () => {
  // [width, safe right, native right-bar inset, content reservation]. 951x669
  // with a 0 bar right is the saved Duo; the rest are narrower bands, no bar
  // geometry, a bar that excludes the band (one relocated 56 pt column, not a
  // second rail), and a plain column.
  const cases: ReadonlyArray<readonly [number, number, number | undefined, number]> = [
    [951, 84, 0, 84],
    [951, 84, undefined, 84],
    [673, 47, 0, 56],
    [951, 84, 84, 140],
    [951, 56, 0, 56],
    [951, 0, 0, 56],
    [951, 20, 0, 56],
  ];
  for (const [width, safeRight, barRight, reservation] of cases) {
    env.width = width;
    env.safe = { top: 60, bottom: 34, left: 0, right: safeRight };
    env.barRight = barRight;
    const ui = await render(<SettingsAppShareNetworkRouteScreen />);
    try {
      const card = cardRight(ui.container);
      if (isAndroid) {
        // No Duo rail on Android, even with a hinge: the cards keep exactly
        // the window's right safe area and the body reserves no rail band.
        expect(ui.rail()).toBeNull();
        expect({ width, safeRight, barRight, ...card }).toEqual({
          width,
          safeRight,
          barRight,
          reserved: 0,
          padding: Math.max(safeRight, 20),
          edge: width - Math.max(safeRight, 20),
        });
        expect(card.edge).toBeGreaterThan(20);
        continue;
      }
      const railLeft = Number.parseFloat(ui.rail()!.style.left);
      // The band is the design column or the system band, never their sum: an
      // 84 pt safe right reserves 84, not 140.
      expect(railLeft).toBe(width - reservation);
      // The rail reserves the band once; the content keeps only its 20 pt gutter.
      expect({
        width,
        safeRight,
        barRight,
        padding: card.padding,
        gap: railLeft - card.edge,
      }).toEqual({ width, safeRight, barRight, padding: 20, gap: 20 });
      // The body reservation is exactly the rail's own panel width.
      expect(card.reserved).toBe(width - railLeft);
      // The cards keep a positive content width inside their 20 pt left gutter.
      expect(card.edge - 20).toBeGreaterThan(0);
    } finally {
      await ui.dispose();
    }
  }

  // The saved geometry, W951 with an 84 pt safe right and a full-width native
  // bar: on the Duo the 84 pt band is the rail, and the cards end 20 pt before
  // it; on Android there is no rail and the safe area pads the cards once.
  env.width = 951;
  env.safe = { top: 60, bottom: 34, left: 0, right: 84 };
  env.barRight = 0;
  const ui = await render(<SettingsAppShareNetworkRouteScreen />);
  try {
    if (isAndroid) {
      expect(ui.container.querySelector("[data-appbar]")).not.toBeNull();
      expect(ui.rail()).toBeNull();
      expect(cardRight(ui.container)).toEqual({ reserved: 0, padding: 84, edge: 867 });
    } else {
      const railLeft = Number.parseFloat(ui.rail()!.style.left);
      expect(railLeft).toBe(867);
      expect(cardRight(ui.container)).toEqual({ reserved: 84, padding: 20, edge: 847 });
    }
  } finally {
    await ui.dispose();
  }
});

test("the cover shows the same single rail and card boundary", async () => {
  // The saved cover: 466x678 with an 84 pt right band. The bar's own limits
  // (24, 0 or none) never add a second column beside the one rail.
  env.hinge = true;
  env.width = 466;
  env.safe = { top: 60, bottom: 34, left: 0, right: 84 };
  for (const barRight of [24, 0, undefined]) {
    env.barRight = barRight;
    const ui = await render(<SettingsAppShareNetworkRouteScreen />);
    try {
      if (isAndroid) {
        // No Duo rail on Android: the window's right band pads the cards once.
        expect(ui.rail()).toBeNull();
        expect(cardRight(ui.container)).toEqual({
          reserved: 0,
          padding: 84,
          edge: 466 - 84,
        });
        continue;
      }
      const railLeft = Number.parseFloat(ui.rail()!.style.left);
      expect(railLeft).toBe(382);
      expect(cardRight(ui.container)).toEqual({ reserved: 84, padding: 20, edge: 362 });
    } finally {
      await ui.dispose();
    }
  }
});

test("off the Duo the window's right safe area still pads the Network content", async () => {
  env.hinge = false;
  env.width = 951;
  env.safe = { top: 60, bottom: 34, left: 0, right: 48 };
  env.barRight = undefined;
  const ui = await render(<SettingsAppShareNetworkRouteScreen />);
  try {
    expect(ui.rail()).toBeNull();
    const card = cardRight(ui.container);
    // No rail owns the band, so the camera rail's inset is honoured exactly.
    expect(card).toEqual({ reserved: 0, padding: 48, edge: 951 - 48 });
  } finally {
    await ui.dispose();
  }
});
