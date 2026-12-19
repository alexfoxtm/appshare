/**
 * Home (Devices) on the iPhone Duo: the controls are the system bar's items and the
 * tabs are the system tab bar, so an empty Devices list keeps its pairing steps but
 * drops its own Add Mac.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

import defaultThemeVariables from "../../../generated-uniwind-default-theme-variables.json";

const env = vi.hoisted(() => ({
  duo: true,
  right: 0,
  width: 1024,
  height: 800,
  isPad: false,
  floating: true,
  layoutToggles: 0,
  navigations: [] as string[],
  pairingMounted: 0,
  pairingMounts: 0,
  tabSets: [] as string[],
  pairingClose: null as null | (() => void),
  searchInput: null as null | { value?: string; onChangeText?: (text: string) => void },
  homePairing: true,
  scanPairing: true,
  hosted: false,
  saved: false,
  tab: "devices" as "favorites" | "devices" | "windows",
  layout: "grid" as "grid" | "list",
  keyboard: { isVisible: false, height: 216 },
  screenOptions: null as null | Record<string, unknown>,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    // The react project compiles Platform.OS per test platform.
    Platform: {
      OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
      get isPad() {
        return env.isPad;
      },
    },
    useWindowDimensions: () => ({ width: env.width, height: env.height, scale: 2, fontScale: 1 }),
    View: ({ children, style }: { children?: ReactNode; style?: object }) => (
      <div style={style}>{children}</div>
    ),
    TextInput: React.forwardRef(function FakeTextInput(
      props: { value?: string; onChangeText?: (text: string) => void },
      ref: React.Ref<HTMLInputElement>,
    ) {
      env.searchInput = props;
      return (
        <input
          ref={ref}
          value={props.value}
          onChange={(event) => props.onChangeText?.(event.currentTarget.value)}
        />
      );
    }),
    Pressable: ({
      children,
      accessibilityLabel,
      onPress,
    }: {
      children?: ReactNode;
      accessibilityLabel?: string;
      onPress?: () => void;
    }) => (
      <button aria-label={accessibilityLabel} onClick={onPress}>
        {children}
      </button>
    ),
  };
});
vi.mock("react-native-svg", () => ({
  default: () => <svg />,
  Circle: () => null,
  Path: () => null,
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
      React.useContext(SafeAreaInsetsContext) ?? { top: 32, bottom: 20, left: 0, right: env.right },
  };
});
vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: typeof env.keyboard) => number) => select(env.keyboard),
}));
vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => true,
  useNavigation: () => ({
    addListener: () => () => {},
    isFocused: () => true,
    canGoBack: () => false,
    goBack: () => {},
    navigate: (name: string) => {
      env.navigations.push(name);
    },
    setParams: () => {},
  }),
}));
vi.mock("effect/reactivity", () => ({ AsyncResult: { isFailure: () => false } }));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
    numberOfLines,
    style,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    numberOfLines?: number;
    style?: React.CSSProperties;
  }) => (
    <span role={accessibilityRole} data-number-of-lines={numberOfLines} style={style}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress?: () => void }) => (
    <button aria-label={label} onClick={onPress} />
  ),
}));
vi.mock("../../components/ui/Menu", () => ({
  Menu: ({
    accessibilityLabel,
    actions = [],
    onPressAction,
    children,
  }: {
    accessibilityLabel?: string;
    actions?: ReadonlyArray<{ id?: string; title: string }>;
    onPressAction?: (event: { nativeEvent: { event: string } }) => void;
    children?: ReactNode;
  }) => (
    <div data-testid="header-menu" aria-label={accessibilityLabel}>
      {children}
      {actions.map((action) => (
        <button
          key={action.id}
          aria-label={action.title}
          onClick={() => onPressAction?.({ nativeEvent: { event: action.id ?? "" } })}
        />
      ))}
    </div>
  ),
}));
vi.mock("../../native/useSystemBars", () => ({ useSystemBars: () => env.duo }));
vi.mock("../../native/StackHeader", () => ({
  NativeStackScreenOptions: (props: { options?: Record<string, unknown> }) => {
    env.screenOptions = props.options ?? null;
    return null;
  },
}));
vi.mock("../../components/ui/Toolbar", () => ({
  Toolbar: Object.assign(
    ({ children }: { children?: ReactNode }) => <nav data-testid="system-bar">{children}</nav>,
    {
      Button: (props: { accessibilityLabel: string; onPress: () => void; disabled?: boolean }) => (
        <button
          aria-label={props.accessibilityLabel}
          disabled={props.disabled}
          onClick={props.onPress}
        />
      ),
      Spacer: (props: { flexible?: boolean }) => (
        <i data-spacer={props.flexible === true ? "flexible" : "fixed"} />
      ),
      Menu: ({
        accessibilityLabel,
        children,
      }: {
        accessibilityLabel?: string;
        children?: ReactNode;
      }) => (
        <div data-rail-menu={accessibilityLabel} role="menu">
          {children}
        </div>
      ),
      MenuAction: ({ children, onPress }: { children?: ReactNode; onPress?: () => void }) => (
        <button role="menuitem" onClick={onPress}>
          {children}
        </button>
      ),
    },
  ),
}));
vi.mock("../../connection/homePairing", () => ({
  home: { isHomePairingAvailable: () => env.homePairing },
}));
vi.mock("../../connection/pairing-command", () => ({
  canScanPairingCode: () => env.scanPairing,
}));
vi.mock("../../state/use-remote-environment-registry", () => ({
  useRemoteConnections: () => ({
    connectedEnvironments: [],
    onReconnectEnvironment: () => {},
    onRemoveEnvironmentPress: () => {},
    onSetEnvironmentEnabled: () => {},
    onSetEnvironmentPinned: async () => null,
    onUpdateEnvironment: () => {},
  }),
}));
vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ scale: 1, fabSize: 56 }),
}));
vi.mock("../navigation/useNavigationContentClearance", () => ({
  useNavigationContentClearance: () => 0,
}));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAndroidFloatingTabs: () => env.floating,
  useAppearancePreferences: () => ({
    themeAppearance: "light",
    themeVariables: defaultThemeVariables.light,
  }),
}));
vi.mock("./ConnectionScrollView", () => ({
  ConnectionScrollView: ({ children, style }: { children?: ReactNode; style?: object }) => (
    <main style={style}>{children}</main>
  ),
}));
vi.mock("./DeviceNavigation", () => ({
  ConnectionsTabBar: () => <nav data-tabbar="true" />,
  ConnectionsSystemTabs: ({ tab, children }: { tab: string; children?: ReactNode }) => (
    <div data-system-tabs={tab}>{children}</div>
  ),
}));
vi.mock("./LocalEnvironmentList", () => ({ LocalEnvironmentList: () => null }));
vi.mock("./LinkedEnvironmentsSection", () => ({ LinkedEnvironmentsSection: () => null }));
vi.mock("./LinkSeveralEnvironments", () => ({ LinkSeveralEnvironmentsAction: () => null }));
vi.mock("./PairEnvironmentSheet", async () => {
  const React = await import("react");
  return {
    PairEnvironmentSheet: ({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) => {
      env.pairingClose = onClose;
      React.useEffect(() => {
        env.pairingMounted += 1;
        env.pairingMounts += 1;
        return () => {
          env.pairingMounted -= 1;
        };
      }, []);
      return (
        <aside data-sheet="pairing">
          <button onClick={onSaved}>Finish pairing</button>
        </aside>
      );
    },
    PairingUnavailable: () => null,
  };
});
vi.mock("./SavedMacMirrorSection", () => ({
  // An empty saved-Mac list shows its empty action; a saved one has rows.
  SavedMacMirrorSection: ({ emptyAction }: { emptyAction?: ReactNode }) =>
    env.saved ? (
      <section data-testid="saved-macs" />
    ) : (
      <section data-testid="saved-macs">{emptyAction}</section>
    ),
}));
vi.mock("./useDevicePreferences", () => ({
  useDevicePreferences: () => ({
    layout: env.layout,
    toggleLayout: () => {
      env.layoutToggles += 1;
    },
    favorites: [],
    toggleFavorite: () => {},
    reconcileFavorites: () => {},
  }),
}));

import { AndroidNavigationSurface } from "../navigation/AndroidNavigationSurface";
import { HomeTabsProvider } from "../navigation/HomeTabsContext";
import { ConnectionsRouteScreen } from "./ConnectionsRouteScreen";

const route = { key: "Connections", name: "Connections", params: undefined } as never;

afterEach(() => {
  env.duo = true;
  env.right = 0;
  env.width = 1024;
  env.height = 800;
  env.isPad = false;
  env.floating = true;
  env.layoutToggles = 0;
  env.navigations = [];
  env.pairingMounted = 0;
  env.pairingMounts = 0;
  env.pairingClose = null;
  env.searchInput = null;
  env.homePairing = true;
  env.scanPairing = true;
  env.hosted = false;
  env.saved = false;
  env.tab = "devices";
  env.layout = "grid";
  env.keyboard.isVisible = false;
  env.screenOptions = null;
  env.tabSets.length = 0;
  vi.unstubAllGlobals();
});

async function render(withNavigation = false) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  const screen = <ConnectionsRouteScreen route={route} />;
  const content = withNavigation ? (
    <AndroidNavigationSurface
      visible
      activeId={env.tab}
      canCompose
      onSelect={() => {}}
      onCompose={() => {}}
    >
      {screen}
    </AndroidNavigationSurface>
  ) : (
    screen
  );
  await act(async () =>
    root.render(
      env.hosted ? (
        <HomeTabsProvider tab={env.tab} setTab={(next) => env.tabSets.push(next)}>
          {content}
        </HomeTabsProvider>
      ) : (
        content
      ),
    ),
  );
  return {
    container,
    dispose: () =>
      act(async () => {
        root.unmount();
        container.remove();
      }),
  };
}

test("on the Duo an empty Devices list keeps its pairing steps and leaves Add Mac to the system bar", async () => {
  const ui = await render();
  try {
    const addMac = ui.container.querySelectorAll('button[aria-label="Add Mac"]');
    expect(addMac).toHaveLength(1);
    expect(addMac[0]!.closest('[data-testid="system-bar"]')).not.toBeNull();
    const empty = ui.container.querySelector('[data-testid="saved-macs"]')!;
    expect(empty.textContent).toContain("Pair Device");
    const bar = ui.container.querySelector<HTMLElement>('[data-testid="system-bar"]')!;
    const searchLabel = () =>
      bar.querySelector('button[aria-label="Clear search"]') ? "Clear search" : "Search";

    // Repeated plus while the sheet is up keeps one host, not one per render.
    await act(async () => (addMac[0] as HTMLButtonElement).click());
    expect(ui.container.querySelector('[data-sheet="pairing"]')).not.toBeNull();
    expect(env.pairingMounted).toBe(1);
    await act(async () =>
      (ui.container.querySelector('button[aria-label="Add Mac"]') as HTMLButtonElement).click(),
    );
    expect(env.pairingMounted).toBe(1);
    expect(env.pairingMounts).toBe(1);

    // Dismissal retires the host before anything can reopen it.
    await act(async () => env.pairingClose!());
    expect(env.pairingMounted).toBe(0);
    expect(ui.container.querySelector('[data-sheet="pairing"]')).toBeNull();

    // Search keeps its field and query under the sheet.
    await act(async () =>
      bar.querySelector<HTMLButtonElement>('button[aria-label="Search"]')!.click(),
    );
    expect(searchLabel()).toBe("Clear search");
    await act(async () => env.searchInput!.onChangeText!("Mac Studio"));
    const input = ui.container.querySelector("input")!;
    expect(input.value).toBe("Mac Studio");
    input.focus();
    expect(document.activeElement).toBe(input);
    await act(async () =>
      (ui.container.querySelector('button[aria-label="Add Mac"]') as HTMLButtonElement).click(),
    );
    expect(document.activeElement).not.toBe(input);
    // Still mounted with its query: no autofocus when the sheet goes away.
    expect(ui.container.querySelector("input")).toBe(input);
    expect(input.value).toBe("Mac Studio");

    // Dismissal restores the search control; the next open is a fresh mount.
    await act(async () => env.pairingClose!());
    expect(env.pairingMounted).toBe(0);
    expect(searchLabel()).toBe("Clear search");
    expect(ui.container.querySelector("input")).toBe(input);
    await act(async () =>
      (ui.container.querySelector('button[aria-label="Add Mac"]') as HTMLButtonElement).click(),
    );
    expect(env.pairingMounted).toBe(1);
    expect(env.pairingMounts).toBe(3);
    // Only a successful save should clear a search that could hide the new Mac.
    await act(async () => ui.container.querySelector<HTMLButtonElement>("aside button")!.click());
    await act(async () => env.pairingClose!());
    expect(ui.container.querySelector("input")).toBeNull();
    expect(searchLabel()).toBe("Search");
  } finally {
    await ui.dispose();
  }
});

test("off the Duo the empty list keeps one Add Mac in the header", async () => {
  env.duo = false;
  const ui = await render();
  try {
    const empty = ui.container.querySelector('[data-testid="saved-macs"]')!;
    expect(empty.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(0);
    expect(empty.textContent).toContain(
      "On your Mac, open AppShare → Pair Device… No account needed.",
    );
    expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(1);
    expect(ui.container.querySelector('[data-testid="system-bar"]')).toBeNull();
    expect(ui.container.querySelector("[data-system-tabs]")).toBeNull();
    expect(ui.container.querySelector("[data-tabbar]")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("with no pairing route the empty list offers no Add Mac or instruction", async () => {
  env.homePairing = false;
  env.scanPairing = false;
  for (const duo of [true, false]) {
    env.duo = duo;
    const ui = await render();
    try {
      expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(0);
      const empty = ui.container.querySelector('[data-testid="saved-macs"]')!;
      expect(empty.textContent).not.toContain("Pair Device");
      expect(empty.textContent).not.toContain("Wi-Fi pairing");
    } finally {
      await ui.dispose();
    }
  }
});

test("on the Duo the system bar and the system tab bar own every control", async () => {
  const ui = await render();
  try {
    // The title and the items are the system navigation bar's; nothing draws its own header.
    expect(env.screenOptions).toMatchObject({ headerShown: true, title: "Devices" });
    expect(ui.container.querySelector('[role="header"]')).toBeNull();
    const bar = ui.container.querySelector<HTMLElement>('[data-testid="system-bar"]')!;
    // Three primary actions, then the flexible spacer that keeps them packed
    // above the tab rail.
    const items = [...bar.querySelectorAll("button[aria-label]")].map((button) =>
      button.getAttribute("aria-label"),
    );
    expect(items).toEqual(["Search", "Add Mac", "Show list view"]);
    expect([...bar.children].at(-1)?.getAttribute("data-spacer")).toBe("flexible");
    // The rest are rows of one native menu, never more buttons in the column.
    const menu = bar.querySelector<HTMLElement>('[data-rail-menu="More options"]')!;
    expect([...menu.querySelectorAll("button")].map((button) => button.textContent)).toEqual([
      "AppShare Network",
      "Settings",
    ]);
    // The tabs are the system tab bar with the list inside it, never the custom bar.
    expect(ui.container.querySelector('[data-system-tabs="devices"] main')).not.toBeNull();
    expect(ui.container.querySelector("[data-tabbar]")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("the header title stays on one line at any text size", async () => {
  // At the largest accessibility text size a wrapping title eats the whole
  // screen: one letter per line above a 16pt-tall list. It stays one line.
  env.duo = false;
  env.hosted = true;
  const ui = await render();
  try {
    const heading = ui.container.querySelector('[role="header"]') as HTMLElement;
    expect(heading.getAttribute("data-number-of-lines")).toBe("1");
  } finally {
    await ui.dispose();
  }
  env.duo = true;
});

test("one tab title, one target-state layout icon and one Add Mac owner per surface", async () => {
  // The title follows the active tab wherever a header shows it.
  env.hosted = true;
  for (const tab of ["favorites", "devices", "windows"] as const) {
    env.tab = tab;
    const ui = await render();
    try {
      // On the Duo the system bar carries the title.
      expect(env.screenOptions?.title).toBe(
        tab === "favorites" ? "Favorites" : tab === "windows" ? "Windows" : "Devices",
      );
    } finally {
      await ui.dispose();
    }
  }
  env.tab = "devices";
  env.hosted = false;

  // Standalone: the header switch names its target with a list/grid glyph, never
  // the hamburger, and is the only Add Mac in the header.
  env.duo = false;
  for (const layout of ["grid", "list"] as const) {
    env.layout = layout;
    const ui = await render();
    try {
      const target = layout === "grid" ? "Show list view" : "Show grid view";
      const icon = layout === "grid" ? "list.number" : "square.grid.2x2";
      expect(
        ui.container.querySelector(`button[aria-label="${target}"] i`)!.getAttribute("data-icon"),
      ).toBe(icon);
      expect(ui.container.querySelector('i[data-icon="line.3.horizontal"]')).toBeNull();
      expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(1);
    } finally {
      await ui.dispose();
    }
  }
  env.saved = true;
  let ui = await render();
  try {
    expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(1);
  } finally {
    await ui.dispose();
  }

  // Hosted root: the navigation surface's FAB is the only Add Mac, and the
  // Settings tab replaces the header avatar shortcut.
  env.saved = false;
  env.hosted = true;
  ui = await render();
  try {
    // The Android transform is the only one where the root host exists; on iOS
    // the header keeps the unhosted fallback entry.
    const hostedAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";
    expect(ui.container.querySelector('[role="header"]')?.textContent).toBe("Devices");
    expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(
      hostedAndroid ? 0 : 1,
    );
    expect(ui.container.querySelector('button[aria-label="Settings"]') === null).toBe(
      hostedAndroid,
    );
  } finally {
    await ui.dispose();
  }

  // Duo: the system bar keeps the single Add Mac.
  env.hosted = false;
  env.duo = true;
  ui = await render();
  try {
    expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(1);
  } finally {
    await ui.dispose();
  }
});

test("a saved Mac switches to Devices without closing the sheet", async () => {
  // The sheet hides the saved list, so the re-read it triggers shows on close:
  // what can be pinned here is the tab switch its handler also does.
  Object.assign(env, { hosted: true, duo: true, tab: "favorites" });
  const ui = await render();
  try {
    await act(async () =>
      ui.container.querySelector<HTMLButtonElement>('button[aria-label="Add Mac"]')!.click(),
    );
    const finish = [...ui.container.querySelectorAll<HTMLButtonElement>("button")].find(
      (button) => button.textContent === "Finish pairing",
    )!;
    await act(async () => finish.click());
    expect(env.tabSets).toEqual(["devices"]);
  } finally {
    await ui.dispose();
  }
});

const android = process.env.T3_MOBILE_TEST_PLATFORM === "android";

test.skipIf(!android)(
  "the hosted header names the tab only when Android navigation drops its labels",
  async () => {
    env.duo = false;
    env.hosted = true;
    for (const [floating, width, height, tab, title, labelled] of [
      [true, 400, 800, "devices", "Devices", true],
      [true, 296, 800, "favorites", "Favorites", false],
      [false, 400, 800, "devices", "Devices", true],
      [false, 400, 200, "windows", "Windows", false],
      [false, 800, 800, "windows", "Windows", true],
    ] as const) {
      Object.assign(env, { floating, width, height, tab });
      const ui = await render(true);
      try {
        const heading = ui.container.querySelector<HTMLElement>('[role="header"]');
        expect(heading?.textContent ?? null).toBe(labelled ? null : title);
        expect(heading?.style.opacity).not.toBe("0");
        expect(ui.container.querySelector(`button[aria-label="${title}"]`)?.textContent).toBe(
          labelled ? title : "",
        );
        expect(
          ui.container
            .querySelector('button[aria-label="Show list view"] i')
            ?.getAttribute("data-icon"),
        ).toBe("list.bullet");
        expect(ui.container.querySelectorAll('button[aria-label="Add Mac"]')).toHaveLength(1);
      } finally {
        await ui.dispose();
      }
    }
  },
);

test.skipIf(android)(
  "only compact iPads fold layout and network into the header menu",
  async () => {
    env.duo = false;
    for (const [width, isPad, compact] of [
      [320, true, true],
      [375, true, true],
      // Half of an 11" iPad in Split View: the full row left the title ~89 pt
      // and it wrapped, so this width folds too.
      [417, true, true],
      [440, true, false],
      [1024, true, false],
      [375, false, false],
    ] as const) {
      Object.assign(env, { width, isPad });
      const ui = await render();
      try {
        const menu = ui.container.querySelector('[data-testid="header-menu"]');
        expect(Boolean(menu)).toBe(compact);
        if (menu) {
          expect(menu.getAttribute("aria-label")).toBe("More actions");
          const trigger = menu.firstElementChild as HTMLElement;
          expect(parseFloat(trigger.style.width)).toBeGreaterThanOrEqual(44);
          expect(parseFloat(trigger.style.height)).toBeGreaterThanOrEqual(44);
        }
        expect(ui.container.querySelector('[role="header"]')?.textContent).toBe("Devices");
        for (const label of ["Search", "Add Mac", "Settings"]) {
          const buttons = ui.container.querySelectorAll(`button[aria-label="${label}"]`);
          expect(buttons).toHaveLength(1);
          expect(buttons[0]!.closest('[data-testid="header-menu"]')).toBeNull();
        }
        for (const label of ["Show list view", "AppShare Network"]) {
          const buttons = ui.container.querySelectorAll<HTMLButtonElement>(
            `button[aria-label="${label}"]`,
          );
          expect(buttons).toHaveLength(1);
          expect(buttons[0]!.closest('[data-testid="header-menu"]')).toBe(menu);
          await act(async () => buttons[0]!.click());
        }
        expect(env.layoutToggles).toBe(1);
        expect(env.navigations).toEqual(["SettingsAppShareNetwork"]);
      } finally {
        await ui.dispose();
        env.layoutToggles = 0;
        env.navigations = [];
      }
    }
  },
);
