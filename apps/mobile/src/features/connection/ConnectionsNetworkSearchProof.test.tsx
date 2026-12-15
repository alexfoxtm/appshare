/**
 * Scratch mounted proof (not a permanent test): the Settings/home search with
 * the IME up, a trip to the AppShare Network route and Back.
 *
 * The rail is the REAL DuoEdgeRail (`resolveDuoRail`), so the content's
 * reservation (from `useDuoEdgeRailInset`) and the rail's own panel are two
 * independent resolutions of the same metrics. The proof runs the matrix of a
 * confirmed right bar (native `rightBarInsets`) and an unconfirmed one, and
 * pins that:
 * - content reservation === owner width - rail panel left (header and scroll),
 * - the rail never overruns the owner,
 * - in the confirmed band the reservation is exactly the rail's width,
 * - in the unconfirmed band the system band stays free.
 * Then it pushes the Network route (blur), comes Back (focus), and records what
 * happens to the query: the blur handler clears the search, so the query does
 * not survive the round trip.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  insets: { top: 60, bottom: 34, left: 0, right: 84 },
  metrics: { hasHinge: true, width: 951, height: 669 } as {
    hasHinge: boolean;
    width: number;
    height: number;
    rightBarInsets?: { top: number; right: number; bottom: number; left: number };
    reservedRegions?: {
      kind: "division" | "occlusion";
      x: number;
      y: number;
      width: number;
      height: number;
    }[];
  },
  keyboard: { isVisible: false, height: 216 },
  focused: true,
  canGoBack: false,
  blur: [] as Array<() => void>,
  focus: [] as Array<() => void>,
  navigateCalls: [] as string[],
  goBackCalls: 0,
  savedQuery: undefined as string | undefined,
  searchInput: null as null | {
    value?: string;
    accessibilityLabel?: string;
    onChangeText?: (text: string) => void;
  },
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: "ios", isPad: false },
    View: ({ children, style }: { children?: ReactNode; style?: object }) => (
      <div style={style}>{children}</div>
    ),
    ScrollView: ({
      children,
      style,
      contentContainerStyle,
    }: {
      children?: ReactNode;
      style?: object;
      contentContainerStyle?: {
        paddingLeft?: number;
        paddingRight?: number;
        alignItems?: string;
        gap?: number;
      };
    }) => (
      <div
        data-scroll="true"
        data-pad-left={contentContainerStyle?.paddingLeft}
        data-pad-right={contentContainerStyle?.paddingRight}
        style={style}
      >
        {children}
      </div>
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
    TextInput: React.forwardRef(function FakeTextInput(
      props: {
        value?: string;
        accessibilityLabel?: string;
        onChangeText?: (text: string) => void;
      },
      ref: React.Ref<HTMLInputElement>,
    ) {
      env.searchInput = props;
      return (
        <input
          ref={ref}
          aria-label={props.accessibilityLabel}
          value={props.value}
          onChange={(event) => props.onChangeText?.(event.currentTarget.value)}
        />
      );
    }),
  };
});
vi.mock("react-native-svg", () => ({
  default: () => <svg />,
  Circle: () => null,
  Path: () => null,
}));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => env.insets,
}));
vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: typeof env.keyboard) => number) => select(env.keyboard),
}));
vi.mock("@react-navigation/native", () => {
  const navigation = {
    addListener: (event: string, callback: () => void) => {
      const list = event === "blur" ? env.blur : event === "focus" ? env.focus : null;
      list?.push(callback);
      return () => {
        const index = list?.indexOf(callback) ?? -1;
        if (index >= 0) list?.splice(index, 1);
      };
    },
    isFocused: () => env.focused,
    canGoBack: () => env.canGoBack,
    goBack: () => {
      env.goBackCalls += 1;
    },
    navigate: (name: string) => {
      env.navigateCalls.push(name);
    },
    setParams: () => {},
    getState: () => ({ routes: [] }),
  };
  return {
    useNavigation: () => navigation,
    useIsFocused: () => env.focused,
    useRoute: () => ({ key: "Connections", name: "Connections", params: undefined }),
  };
});
vi.mock("effect/reactivity", () => ({ AsyncResult: { isFailure: () => false } }));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/GlassSurface", () => ({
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
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => env.metrics,
}));
vi.mock("../../connection/homePairing", () => ({
  home: { isHomePairingAvailable: () => false },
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
vi.mock("./ConnectionScrollView", () => ({
  ConnectionScrollView: ({ children, style }: { children?: ReactNode; style?: object }) => (
    <main style={style}>{children}</main>
  ),
}));
vi.mock("./DeviceNavigation", () => ({ ConnectionsTabBar: () => null }));
vi.mock("./LocalEnvironmentList", () => ({ LocalEnvironmentList: () => null }));
vi.mock("./LinkedEnvironmentsSection", () => ({ LinkedEnvironmentsSection: () => null }));
vi.mock("./LinkSeveralEnvironments", () => ({ LinkSeveralEnvironmentsAction: () => null }));
vi.mock("./PairEnvironmentSheet", () => ({
  canScanPairingCode: () => false,
  PairEnvironmentSheet: () => null,
  PairingUnavailable: () => null,
}));
vi.mock("./SavedMacMirrorSection", () => ({
  SavedMacMirrorSection: ({ query }: { query?: string }) => {
    env.savedQuery = query;
    return <section data-testid="saved-macs" />;
  },
}));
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
  env.insets = { top: 60, bottom: 34, left: 0, right: 84 };
  env.metrics = { hasHinge: true, width: 951, height: 669 };
  env.keyboard = { isVisible: false, height: 216 };
  env.focused = true;
  env.canGoBack = false;
  env.blur = [];
  env.focus = [];
  env.navigateCalls = [];
  env.goBackCalls = 0;
  env.savedQuery = undefined;
  env.searchInput = null;
  vi.unstubAllGlobals();
});

async function render() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  const rerender = () => act(async () => root.render(<ConnectionsRouteScreen route={route} />));
  await rerender();
  return {
    container,
    rerender,
    dispose: () =>
      act(async () => {
        root.unmount();
        container.remove();
      }),
  };
}

type Ui = Awaited<ReturnType<typeof render>>;

function button(ui: Ui, label: string) {
  return ui.container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
}

function railButton(ui: Ui, label: string) {
  return ui.container
    .querySelector<HTMLElement>('[data-testid="connections-duo-rail"]')!
    .querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
}

function headerReservation(ui: Ui) {
  // The header view is the one div that charges the rail inset; the scroll
  // surface charges it on <main>.
  const header = [...ui.container.querySelectorAll<HTMLElement>("div")].find(
    (element) => element.style.marginRight !== "",
  );
  return Number.parseFloat(header?.style.marginRight ?? "NaN");
}

/** Header + scroll reservation and the rail's own panel, resolved separately. */
function geometry(ui: Ui) {
  const rail = ui.container.querySelector<HTMLElement>('[data-testid="connections-duo-rail"]')!;
  const scroll = ui.container.querySelector<HTMLElement>("main")!;
  return {
    ownerWidth: env.metrics.width,
    railLeft: Number.parseFloat(rail.style.left),
    railWidth: Number.parseFloat(rail.style.width),
    headerReservation: headerReservation(ui),
    scrollReservation: Number.parseFloat(scroll.style.marginRight),
  };
}

function expectAgreement(ui: Ui) {
  const resolved = geometry(ui);
  const reservation = resolved.ownerWidth - resolved.railLeft;
  expect(Number.isFinite(resolved.railLeft)).toBe(true);
  expect(resolved.railLeft + resolved.railWidth).toBeLessThanOrEqual(resolved.ownerWidth);
  expect(resolved.headerReservation).toBe(reservation);
  expect(resolved.scrollReservation).toBe(reservation);
  return resolved;
}

for (const bar of ["confirmed", "unknown"] as const) {
  test(`search IME -> Network route -> Back leaves rail width and scroll reservation agreeing (${bar} right bar)`, async () => {
    env.metrics =
      bar === "confirmed"
        ? {
            hasHinge: true,
            width: 951,
            height: 669,
            rightBarInsets: { top: 60, right: 36, bottom: 0, left: 0 },
          }
        : { hasHinge: true, width: 951, height: 669 };
    const ui = await render();
    try {
      // No search: the header and the long list already share one reservation.
      const idle = expectAgreement(ui);
      if (bar === "confirmed") {
        expect([idle.railLeft, idle.railWidth, idle.scrollReservation]).toEqual([867, 84, 84]);
      } else {
        // The unconfirmed band stays free: 56 pt panel against its left edge.
        expect([idle.railLeft, idle.railWidth, idle.scrollReservation]).toEqual([811, 56, 140]);
        expect(idle.railLeft + idle.railWidth).toBe(env.metrics.width - env.insets.right);
      }

      // Open the search field and bring the IME up.
      await act(async () => railButton(ui, "Search")!.click());
      env.keyboard.isVisible = true;
      await ui.rerender();
      expect(ui.container.querySelector('input[aria-label="Search by name"]')).not.toBeNull();

      // IME composition: intermediate and committed text both arrive as events.
      await act(async () => env.searchInput!.onChangeText!("m"));
      await act(async () => env.searchInput!.onChangeText!("ma"));
      await act(async () => env.searchInput!.onChangeText!("mac"));
      expect(env.savedQuery).toBe("mac");

      // With the IME up the rail and the content still resolve one viewport.
      const withIme = expectAgreement(ui);
      expect(withIme).toEqual(idle);
      // The rail has a confirmed lane for its controls above the IME.
      const rail = ui.container.querySelector<HTMLElement>('[data-testid="connections-duo-rail"]')!;
      expect(rail.querySelectorAll("button").length).toBeGreaterThan(0);

      // The Network route owns the next screen: push blurs this one.
      await act(async () => railButton(ui, "AppShare Network")!.click());
      expect(env.navigateCalls).toEqual(["SettingsAppShareNetwork"]);
      env.focused = false;
      await act(async () => {
        for (const callback of [...env.blur]) callback();
      });
      await ui.rerender();
      // Blur closes the search and drops the IME.
      expect(ui.container.querySelector('input[aria-label="Search by name"]')).toBeNull();
      env.keyboard.isVisible = false;

      // Back pops the route: the screen focuses and re-renders.
      env.focused = true;
      await act(async () => {
        env.goBackCalls += 1;
        for (const callback of [...env.focus]) callback();
      });
      await ui.rerender();

      // Given that navigation behavior, the query does not survive: the blur
      // handler clears it, and the search comes back closed and empty.
      expect(env.savedQuery).toBe("");
      expect(ui.container.querySelector('input[aria-label="Search by name"]')).toBeNull();
      expect(railButton(ui, "Search")).not.toBeNull();
      expectAgreement(ui);
      await act(async () => railButton(ui, "Search")!.click());
      expect(ui.container.querySelector<HTMLInputElement>('input[aria-label="Search by name"]')!.value).toBe("");
    } finally {
      await ui.dispose();
    }
  });
}

// UNKNOWN, not a confirmed failure: the harness can order the IME commit
// after the navigation blur's clear, leaving the query set while the search is
// closed. iOS may instead commit marked text before the blur reaches JS (RN's
// textInputDidChange emits onChange, textInputDidEndEditing emits onBlur), so
// this needs a device run to become a real finding. No product patch on this
// evidence alone.
test.fails("UNKNOWN: an IME commit ordered after blur leaves a hidden query", async () => {
  const ui = await render();
  try {
    await act(async () => railButton(ui, "Search")!.click());
    env.keyboard.isVisible = true;
    await ui.rerender();
    await act(async () => env.searchInput!.onChangeText!("ma"));
    // Push blurs the screen; the blur handler clears the query.
    env.focused = false;
    await act(async () => {
      for (const callback of [...env.blur]) callback();
      // The IME commits the marked text as the field goes away, before the
      // blur-triggered render is processed.
      env.searchInput!.onChangeText!("mac");
    });
    await ui.rerender();
    env.focused = true;
    await ui.rerender();
    expect({ query: env.savedQuery, searchOpen: ui.container.querySelector('input[aria-label="Search by name"]') !== null }).toEqual({ query: "", searchOpen: false });
  } finally {
    await ui.dispose();
  }
});
