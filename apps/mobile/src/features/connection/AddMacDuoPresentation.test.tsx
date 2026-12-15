/**
 * Duo Add Mac: one Close through the native presentation lifecycle.
 *
 * Unlike the component pins, this walks the composed path
 * ConnectionsRouteScreen -> PairEnvironmentSheet -> Sheet and models the
 * native sheet at the react-native boundary:
 *
 * - a FormSheet mount is one presented controller; changing detents never
 *   recreates it, and a controller that is dismissing is still on screen
 *   (with its header action) until the dismissal completes;
 * - header bar items are reconciled on one UINavigationItem (replaced, never
 *   appended), so a second Close can only come from a second live owner;
 * - Find and Scan present a separate native pairing host over the sheet; its
 *   dismissal returns to the same sheet.
 *
 * The Close invariant is checked after every step: header/search (the
 * Devices rail keeps its idle magnifier, never a second X, while the sheet is
 * up), both form-sheet detents, a dismissed scanner and a reopen.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

type HeaderItem = {
  readonly label: string;
  readonly identifier?: string;
  readonly disabled?: boolean;
  readonly onPress?: () => void;
};

type NativeSheet = {
  readonly id: number;
  presented: boolean;
  dismissing: boolean;
  detents: readonly number[];
  detentIndex: number;
  headerItems: readonly HeaderItem[];
  preventNativeDismiss?: boolean;
  onDismiss?: () => void;
  onNativeDismiss?: () => void;
  onDetentChanged?: (index: number) => void;
};

type PairingHost = {
  readonly id: number;
  readonly resolve: (value: unknown) => void;
};

const native = vi.hoisted(() => ({
  sheets: [] as NativeSheet[],
  pairingHosts: [] as PairingHost[],
  nextSheet: 1,
  nextPairing: 1,
}));

function liveSheets() {
  return native.sheets.filter((sheet) => sheet.presented);
}

function headerCloses() {
  return liveSheets().flatMap((sheet) =>
    sheet.headerItems.filter((item) => item.label.startsWith("Close")),
  );
}

function settleSheetDismissal(sheet: NativeSheet = liveSheets()[liveSheets().length - 1]!) {
  sheet.presented = false;
  sheet.dismissing = false;
  sheet.onDismiss?.();
}

function swipeSheetAway(sheet: NativeSheet = liveSheets()[liveSheets().length - 1]!) {
  sheet.presented = false;
  sheet.dismissing = false;
  sheet.onNativeDismiss?.();
}

function setDetent(index: number, sheet: NativeSheet = liveSheets()[liveSheets().length - 1]!) {
  sheet.detentIndex = index;
  sheet.onDetentChanged?.(index);
}

const harness = vi.hoisted(() => ({
  right: 47,
  present: vi.fn(),
  cancel: vi.fn(),
  cancelNetwork: vi.fn(),
  anchorTag: 42 as unknown,
  focused: true,
  blurListeners: [] as Array<() => void>,
  appState: { current: "active" },
  announce: vi.fn(),
  focus: vi.fn(),
}));

vi.hoisted(() => {
  // PairingAnchor looks up the Android view while its module is imported.
  vi.stubGlobal("expo", {
    getViewConfig: (moduleName: string, viewName?: string) =>
      moduleName === "AppShareNetwork" && viewName === "PairingAnchor" ? {} : null,
  });
});

vi.mock("expo", async () => {
  const React = await import("react");
  return {
    requireOptionalNativeModule: () => ({
      isHomePairingAvailable: () => true,
      localNetworkAccess: () => "granted",
      presentHomePairing: harness.present,
      cancelHomePairing: harness.cancel,
      listHomeMacs: async () => [],
      forgetHomeMac: async () => {},
      addListener: () => ({ remove: () => {} }),
      startHomeDiscovery: () => "discovery-token",
      stopHomeDiscovery: () => {},
    }),
    requireNativeView: () =>
      React.forwardRef(function FakeAnchor(
        props: { readonly onLayout?: () => void },
        ref: unknown,
      ) {
        React.useImperativeHandle(ref as never, () => ({ fakeAnchor: true }), []);
        React.useEffect(() => {
          props.onLayout?.();
        }, [props.onLayout]);
        return null;
      }),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = {
    isFocused: () => harness.focused,
    addListener: (event: string, listener: () => void) => {
      if (event === "blur") harness.blurListeners.push(listener);
      return () => {
        const index = harness.blurListeners.indexOf(listener);
        if (index >= 0) harness.blurListeners.splice(index, 1);
      };
    },
    canGoBack: () => false,
    goBack: () => {},
    navigate: () => {},
    setParams: () => {},
  };
  return {
    useNavigation: () => navigation,
    useIsFocused: () => harness.focused,
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: "ios", isPad: false, Version: "27.1" },
    useWindowDimensions: () => ({ width: 900, height: 1350, fontScale: 1 }),
    AppState: {
      get currentState() {
        return harness.appState.current;
      },
      isAvailable: true,
      addEventListener: () => ({ remove: () => {} }),
    },
    AccessibilityInfo: {
      announceForAccessibility: harness.announce,
      setAccessibilityFocus: harness.focus,
      addEventListener: () => ({ remove: () => {} }),
      isScreenReaderEnabled: async () => false,
    },
    Linking: { openSettings: async () => {} },
    Pressable: ({
      onPress,
      disabled,
      accessibilityRole,
      accessibilityLabel,
      children,
      style,
    }: {
      onPress?: () => void;
      disabled?: boolean;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      children?: ReactNode;
      style?: object | ((state: { pressed: boolean }) => object);
    }) => (
      <button
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
        style={typeof style === "function" ? style({ pressed: false }) : style}
      >
        {children}
      </button>
    ),
    View: ({
      children,
      style,
      accessibilityLabel,
      accessibilityRole,
    }: {
      children?: ReactNode;
      style?: object;
      accessibilityLabel?: string;
      accessibilityRole?: string;
    }) => (
      <div role={accessibilityRole} aria-label={accessibilityLabel} style={style}>
        {children}
      </div>
    ),
    ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll>{children}</div>,
    StyleSheet: { absoluteFill: { position: "absolute", inset: 0 } },
    TextInput: (props: { readonly onChangeText?: (text: string) => void }) => (
      <input onChange={(event) => props.onChangeText?.(event.currentTarget.value)} />
    ),
    findNodeHandle: () => harness.anchorTag,
  };
});

vi.mock("react-native-svg", () => ({
  default: () => <svg />,
  Circle: () => null,
  Path: () => null,
  Defs: () => null,
  RadialGradient: () => null,
  Rect: () => null,
  Stop: () => null,
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: harness.right }),
  SafeAreaProvider: ({ children }: { children?: ReactNode }) => <>{children}</>,
  SafeAreaView: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));

vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: () => 0,
}));

// The native sheet boundary. One mount is one presented controller; its header
// owns one reconciled item array until the controller is torn down.
vi.mock("react-native-screens", async () => {
  const React = await import("react");
  const FormSheet = (props: {
    children?: ReactNode;
    isOpen: boolean;
    detents: readonly number[];
    onDismiss?: () => void;
    onNativeDismiss?: () => void;
    preventNativeDismiss?: boolean;
  }) => {
    const hostRef = React.useRef<NativeSheet | null>(null);
    if (hostRef.current === null) {
      hostRef.current = {
        id: native.nextSheet++,
        presented: true,
        dismissing: false,
        detents: props.detents,
        detentIndex: 0,
        headerItems: [],
      };
      native.sheets.push(hostRef.current);
    }
    const host = hostRef.current;
    host.detents = props.detents;
    host.preventNativeDismiss = props.preventNativeDismiss;
    host.onDismiss = props.onDismiss;
    host.onNativeDismiss = props.onNativeDismiss;
    if (!props.isOpen && !host.dismissing) {
      // Animated native dismissal: the controller and its header stay on
      // screen until the completion callback.
      host.dismissing = true;
    }
    React.useEffect(
      () => () => {
        // RNSSheetHostComponentView.invalidate dismisses non-animated and
        // emits no onDismiss.
        host.presented = false;
        native.sheets = native.sheets.filter((sheet) => sheet !== host);
      },
      [host],
    );
    return (
      <section data-native-sheet={host.id} data-dismissing={host.dismissing}>
        {props.children}
      </section>
    );
  };
  return {
    FormSheet,
    ScreenStack: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  };
});

vi.mock("../../native/ThemedScreenStack", async () => {
  const React = await import("react");
  return {
    NativeScreen: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    // UINavigationItem: the item array is replaced on every update, never appended.
    NativeHeader: (props: {
      title?: string;
      headerRightBarButtonItems?: readonly (HeaderItem & { accessibilityLabel?: string })[];
    }) => {
      // One sheet is mounted at a time, and its content renders after the host.
      const host = native.sheets[native.sheets.length - 1];
      const items: HeaderItem[] = (props.headerRightBarButtonItems ?? []).map((item) => ({
        ...item,
        label: item.accessibilityLabel ?? item.label ?? "",
      }));
      if (host) host.headerItems = items;
      return (
        <div data-native-header data-title={props.title}>
          {items.map((item) => (
            <button
              key={item.identifier ?? item.label}
              aria-label={item.label}
              data-identifier={item.identifier}
              disabled={item.disabled}
              onClick={item.onPress}
            >
              {item.label}
            </button>
          ))}
        </div>
      );
    },
  };
});

vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => ({ hasHinge: true }),
  useNativeLayoutMetricsDeadline: () => 0,
  useDuoBottomBarInset: () => undefined,
}));

vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children, accessibilityRole }: { children?: ReactNode; accessibilityRole?: string }) => (
    <span role={accessibilityRole}>{children}</span>
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    onPress,
    disabled,
  }: {
    label: string;
    onPress?: () => void;
    disabled?: boolean;
  }) => (
    <button aria-label={label} disabled={disabled} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/GlassSurface", async () => {
  const React = await import("react");
  return {
    GlassSurface: (props: { children?: ReactNode; testID?: string; style?: object }) =>
      React.createElement(
        "div",
        { "data-testid": props.testID, style: props.style },
        props.children,
      ),
  };
});

vi.mock("../../connection/HomeDiscoverySection", () => ({
  HomeDiscoverySection: () => null,
}));
vi.mock("../../connection/pairing-command", () => ({
  scanPairing: { kind: "scan-pairing" },
  isAppSharePairingAvailable: () => true,
  cancelNetworkPairing: harness.cancelNetwork,
}));
vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand:
    () =>
    async (input: { mountToken: string; requestId: string }) => {
      const id = native.nextPairing++;
      return new Promise((resolve) => {
        native.pairingHosts.push({ id, resolve });
      });
    },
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
vi.mock("../navigation/HomeTabsContext", () => ({
  useHomeTab: () => ["devices", () => {}],
  useHomeTabsHosted: () => false,
}));
vi.mock("../navigation/useNavigationContentClearance", () => ({
  useNavigationContentClearance: () => 0,
}));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "light" }),
}));
vi.mock("./ConnectionScrollView", async () => {
  const React = await import("react");
  return {
    ConnectionScrollView: ({ children }: { children?: ReactNode }) =>
      React.createElement("main", null, children),
  };
});
vi.mock("./DeviceNavigation", () => ({ ConnectionsTabBar: () => null }));
vi.mock("./LocalEnvironmentList", () => ({ LocalEnvironmentList: () => null }));
vi.mock("./LinkedEnvironmentsSection", () => ({ LinkedEnvironmentsSection: () => null }));
vi.mock("./LinkSeveralEnvironments", () => ({ LinkSeveralEnvironmentsAction: () => null }));
vi.mock("./SavedMacMirrorSection", () => ({ SavedMacMirrorSection: () => null }));
vi.mock("./useDevicePreferences", () => ({
  useDevicePreferences: () => ({
    layout: "grid",
    toggleLayout: () => {},
    favorites: [],
    toggleFavorite: () => {},
    reconcileFavorites: () => {},
  }),
}));

import { ConnectionsRouteScreen } from "./ConnectionsRouteScreen";

const route = { key: "Connections", name: "Connections", params: undefined } as never;

afterEach(() => {
  native.sheets = [];
  native.pairingHosts = [];
  harness.present.mockReset();
  harness.cancel.mockReset();
  harness.cancelNetwork.mockReset();
  harness.focused = true;
  harness.blurListeners = [];
  vi.unstubAllGlobals();
});

async function render() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  // One presented native pairing host per call, settled when the test dismisses it.
  harness.present.mockImplementation(
    () =>
      new Promise((resolve) => {
        native.pairingHosts.push({ id: native.nextPairing++, resolve });
      }),
  );
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  await act(async () => root.render(<ConnectionsRouteScreen route={route} />));
  const button = (label: string) =>
    [...container.querySelectorAll<HTMLButtonElement>("button")].find(
      (candidate) =>
        candidate.getAttribute("aria-label") === label || candidate.textContent === label,
    ) ?? null;
  const press = async (label: string) => {
    const target = button(label);
    if (target === null) throw new Error(`No button ${label}`);
    await act(async () => target.click());
  };
  return {
    container,
    button,
    press,
    all: (label: string) =>
      [...container.querySelectorAll<HTMLButtonElement>("button")].filter(
        (candidate) => candidate.getAttribute("aria-label") === label,
      ),
    dispose: () =>
      act(async () => {
        root.unmount();
        container.remove();
      }),
  };
}

function expectOneClose(ui: Awaited<ReturnType<typeof render>>, step: string) {
  expect(headerCloses(), `${step}: native header Close owners`).toHaveLength(1);
  expect(
    ui.all("Close Add Mac"),
    `${step}: no second drawn Close`,
  ).toHaveLength(1);
  expect(liveSheets(), `${step}: one presented native sheet`).toHaveLength(1);
}

// The Duo is iOS-only; the react project compiles Platform per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

it("keeps one Close across header/search, detents, a dismissed scanner and reopen", async () => {
  if (isAndroid) return;
  const ui = await render();
  try {
    // Header/search: open the Devices search, so the rail owns a Clear search X.
    await ui.press("Search");
    expect(ui.all("Clear search")).toHaveLength(1);
    expect(ui.all("Close Add Mac")).toHaveLength(0);

    // Add Mac presents one native sheet with the single header Close.
    await ui.press("Add Mac");
    expectOneClose(ui, "opened");
    expect(ui.container.querySelector('[data-testid="sheet-duo-rail"]')).toBeNull();
    // The dimmed Devices rail keeps its idle magnifier: no second X, even at the
    // half detent where that rail stays visible behind the sheet.
    expect(ui.all("Clear search")).toHaveLength(0);
    expect(ui.all("Search")).toHaveLength(1);
    expect(liveSheets()[0]!.detentIndex).toBe(0);

    // Form-sheet detents: expanding and collapsing is the same controller and
    // the same single header item, not a re-presentation.
    const host = liveSheets()[0]!;
    expect(host.detents).toEqual([0.5, 1]);
    const headerItem = host.headerItems[0];
    await act(async () => setDetent(1));
    expect(liveSheets()[0]).toBe(host);
    expect(host.headerItems[0]).toBe(headerItem);
    expectOneClose(ui, "maximum detent");
    await act(async () => setDetent(0));
    expect(liveSheets()[0]).toBe(host);
    expect(host.headerItems[0]).toBe(headerItem);
    expectOneClose(ui, "half detent");

    // Dismissed scanner: Find presents a native pairing host over the sheet.
    // The sheet's Close stays drawn but guarded, never doubled.
    await ui.press("Find nearby Macs");
    expect(native.pairingHosts).toHaveLength(1);
    expectOneClose(ui, "scanner presented");
    expect(headerCloses()[0]!.disabled).toBe(true);
    expect(host.preventNativeDismiss).toBe(true);
    // Cancelling the scanner returns to the same sheet with Close live again.
    await act(async () => {
      native.pairingHosts[0]!.resolve({ status: "cancelled" });
      native.pairingHosts.splice(0, 1);
    });
    expect(liveSheets()[0]).toBe(host);
    expectOneClose(ui, "scanner dismissed");
    expect(headerCloses()[0]!.disabled).toBe(false);
    expect(host.preventNativeDismiss).toBe(false);

    // Reopening: the header Close requests dismissal; the sheet stays on
    // screen (one Close, disabled) until the native completion, then the route
    // tears it down and the rail restores its Clear search control.
    await ui.press("Close Add Mac");
    expect(host.dismissing).toBe(true);
    expectOneClose(ui, "dismissing");
    expect(headerCloses()[0]!.disabled).toBe(true);
    await act(async () => settleSheetDismissal(host));
    expect(liveSheets()).toHaveLength(0);
    expect(native.sheets).toHaveLength(0);
    expect(ui.all("Clear search")).toHaveLength(1);

    // A fresh open is a fresh native host with exactly one Close.
    await ui.press("Add Mac");
    expectOneClose(ui, "reopened");
    expect(liveSheets()[0]!.id).not.toBe(host.id);
    expect(ui.all("Clear search")).toHaveLength(0);

    // A saved scan leaves the sheet directly: the route tears the native host
    // down without a Close completion, and the next open is again one host
    // with one Close.
    await ui.press("Find nearby Macs");
    await act(async () => {
      native.pairingHosts[0]!.resolve({ status: "saved", macId: "0123456789ABCDEF" });
      native.pairingHosts.splice(0, 1);
    });
    expect(native.sheets).toHaveLength(0);
    await ui.press("Add Mac");
    expectOneClose(ui, "reopened after saved scan");
  } finally {
    await ui.dispose();
  }
});

it("ignores a stale native completion from the dismissed sheet after reopen", async () => {
  if (isAndroid) return;
  const ui = await render();
  try {
    await ui.press("Add Mac");
    const first = liveSheets()[0]!;
    // The route leaves while the sheet is up: the sheet retires its mount.
    await act(async () => {
      harness.focused = false;
      for (const listener of harness.blurListeners.slice()) listener();
    });
    expect(native.sheets).toHaveLength(0);
    harness.focused = true;
    await ui.press("Add Mac");
    expectOneClose(ui, "reopened after blur");
    // A late completion for the retired presentation must not close or
    // re-present the newer sheet.
    await act(async () => settleSheetDismissal(first));
    expectOneClose(ui, "stale completion");
    expect(headerCloses()[0]!.disabled).toBe(false);
  } finally {
    await ui.dispose();
  }
});
