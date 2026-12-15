/**
 * Home (Devices) on the iPhone Duo: every control is on the right-edge rail,
 * so an empty Devices list keeps its pairing steps but drops its own Add Mac.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  duo: true,
  right: 0,
  pairingMounted: 0,
  pairingMounts: 0,
  pairingClose: null as null | (() => void),
  searchInput: null as null | { value?: string; onChangeText?: (text: string) => void },
  homePairing: true,
  scanPairing: true,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: "ios", isPad: false },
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
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 32, bottom: 20, left: 0, right: env.right }),
}));
vi.mock("@react-navigation/native", () => ({
  useIsFocused: () => true,
  useNavigation: () => ({
    addListener: () => () => {},
    isFocused: () => true,
    canGoBack: () => false,
    goBack: () => {},
    navigate: () => {},
    setParams: () => {},
  }),
}));
vi.mock("effect/reactivity", () => ({ AsyncResult: { isFailure: () => false } }));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-icon={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress?: () => void }) => (
    <button aria-label={label} onClick={onPress} />
  ),
}));
vi.mock("../../components/ui/DuoEdgeRail", () => ({
  DUO_EDGE_RAIL_WIDTH: 56,
  useDuoEdgeRail: () => env.duo,
  useDuoEdgeRailInset: () => (env.duo ? 56 + env.right : 0),
}));
vi.mock("../../connection/homePairing", () => ({
  home: { isHomePairingAvailable: () => env.homePairing },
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
  ConnectionScrollView: ({ children }: { children?: ReactNode }) => <main>{children}</main>,
}));
vi.mock("./ConnectionsDuoRail", () => ({
  ConnectionsDuoRail: (props: {
    onAddMac: (() => void) | null;
    searchOpen: boolean;
    onToggleSearch: () => void;
  }) => (
    <nav data-testid="connections-duo-rail" data-search-open={String(props.searchOpen)}>
      {props.onAddMac ? <button aria-label="Add Mac" onClick={props.onAddMac} /> : null}
      <button
        aria-label={props.searchOpen ? "Clear search" : "Search"}
        onClick={props.onToggleSearch}
      />
    </nav>
  ),
}));
vi.mock("./DeviceNavigation", () => ({ ConnectionsTabBar: () => <nav data-tabbar="true" /> }));
vi.mock("./LocalEnvironmentList", () => ({ LocalEnvironmentList: () => null }));
vi.mock("./LinkedEnvironmentsSection", () => ({ LinkedEnvironmentsSection: () => null }));
vi.mock("./LinkSeveralEnvironments", () => ({ LinkSeveralEnvironmentsAction: () => null }));
vi.mock("./PairEnvironmentSheet", async () => {
  const React = await import("react");
  return {
    canScanPairingCode: () => env.scanPairing,
    PairEnvironmentSheet: ({ onClose }: { onClose: () => void }) => {
      env.pairingClose = onClose;
      React.useEffect(() => {
        env.pairingMounted += 1;
        env.pairingMounts += 1;
        return () => {
          env.pairingMounted -= 1;
        };
      }, []);
      return <aside data-sheet="pairing" />;
    },
    PairingUnavailable: () => null,
  };
});
vi.mock("./SavedMacMirrorSection", () => ({
  // An empty saved-Mac list shows its empty action.
  SavedMacMirrorSection: ({ emptyAction }: { emptyAction?: ReactNode }) => (
    <section data-testid="saved-macs">{emptyAction}</section>
  ),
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
  env.duo = true;
  env.right = 0;
  env.pairingMounted = 0;
  env.pairingMounts = 0;
  env.pairingClose = null;
  env.searchInput = null;
  env.homePairing = true;
  env.scanPairing = true;
  vi.unstubAllGlobals();
});

async function render() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.appendChild(container);
  const root = createRoot(container);
  await act(async () => root.render(<ConnectionsRouteScreen route={route} />));
  return {
    container,
    dispose: () =>
      act(async () => {
        root.unmount();
        container.remove();
      }),
  };
}

test("on the Duo an empty Devices list keeps its pairing steps and leaves Add Mac to the rail", async () => {
  const ui = await render();
  try {
    const addMac = ui.container.querySelectorAll('button[aria-label="Add Mac"]');
    expect(addMac).toHaveLength(1);
    expect(addMac[0]!.closest('[data-testid="connections-duo-rail"]')).not.toBeNull();
    const empty = ui.container.querySelector('[data-testid="saved-macs"]')!;
    expect(empty.textContent).toContain("Pair Device");
    const rail = ui.container.querySelector<HTMLElement>('[data-testid="connections-duo-rail"]')!;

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

    // Search keeps its field and query under the sheet, while the dimmed rail
    // shows its idle magnifier instead of Clear search.
    await act(async () =>
      rail.querySelector<HTMLButtonElement>('button[aria-label="Search"]')!.click(),
    );
    expect(rail.dataset.searchOpen).toBe("true");
    await act(async () => env.searchInput!.onChangeText!("Mac Studio"));
    const input = ui.container.querySelector("input")!;
    expect(input.value).toBe("Mac Studio");
    input.focus();
    expect(document.activeElement).toBe(input);
    await act(async () =>
      (ui.container.querySelector('button[aria-label="Add Mac"]') as HTMLButtonElement).click(),
    );
    expect(rail.dataset.searchOpen).toBe("false");
    expect(document.activeElement).not.toBe(input);
    // Still mounted with its query: no autofocus when the sheet goes away.
    expect(ui.container.querySelector("input")).toBe(input);
    expect(input.value).toBe("Mac Studio");

    // Dismissal restores the search control; the next open is a fresh mount.
    await act(async () => env.pairingClose!());
    expect(env.pairingMounted).toBe(0);
    expect(rail.dataset.searchOpen).toBe("true");
    expect(ui.container.querySelector("input")).toBe(input);
    await act(async () =>
      (ui.container.querySelector('button[aria-label="Add Mac"]') as HTMLButtonElement).click(),
    );
    expect(env.pairingMounted).toBe(1);
    expect(env.pairingMounts).toBe(3);
  } finally {
    await ui.dispose();
  }
});

test("on the Duo the heading stops short of the rail and its right safe-area inset", async () => {
  env.right = 47;
  const ui = await render();
  try {
    const heading = ui.container.querySelector("main")!.previousElementSibling as HTMLElement;
    expect(heading.style.marginRight).toBe("103px");
    expect(ui.container.querySelector("[data-tabbar]")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

test("off the Duo the empty list keeps its own Add Mac beside the header's", async () => {
  env.duo = false;
  const ui = await render();
  try {
    const empty = ui.container.querySelector('[data-testid="saved-macs"]')!;
    expect(empty.querySelector('button[aria-label="Add Mac"]')).not.toBeNull();
    expect(
      empty.textContent!.split("On your Mac, open AppShare → Pair Device… No account needed."),
    ).toHaveLength(2);
    expect(ui.container.querySelector('[data-testid="connections-duo-rail"]')).toBeNull();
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
