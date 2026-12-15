import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";
import { AsyncResult } from "effect/reactivity";
import * as Cause from "effect/Cause";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";
import { deviceFavoriteKey } from "./savedMacs";
import { home } from "../../connection/homePairing";
import { confirm } from "../../components/ui/Dialog";

/** The Pressable mock keeps each render's exact onPress closure on the node. */
type CapturedButton = HTMLButtonElement & { readonly press?: () => void };

const harness = vi.hoisted(() => ({
  rows: [] as Array<{
    macId: string;
    name: string;
    source: "wifi" | "network" | "legacy";
    state: "saved" | "re-pair-required";
    revision: string;
  }>,
  snapshot: null as null | { status: "locked" | "unreadable" | "unavailable" },
  reads: 0,
  access: "unknown" as "granted" | "denied" | "unknown",
  pairing: true,
  scan: false,
  anchor: null as unknown,
  /** The first read never answers: the section is in its missing state. */
  holdRead: false,
  dimensions: { width: 375, height: 667, fontScale: 1, scale: 2 },
  focused: true,
  navigation: { isFocused: () => harness.focused, addListener: () => () => {}, navigate: vi.fn() },
  launchTerminal: vi.fn(),
  mirrorAvailable: true,
  savePreferences: vi.fn(),
  toggleFavorite: vi.fn(),
  focus: vi.fn(),
  /** Every View tag currently mounted, so a focus handoff can be checked to land on a live node. */
  mounted: new Set<number>(),
  symbols: [] as Array<unknown>,
  onLayout: null as null | ((event: {
    readonly nativeEvent: { readonly layout: { readonly width: number; readonly height: number } };
  }) => void),
  panHandlers: {} as Record<string, (...args: never[]) => void>,
}));

vi.mock("../../state/preferences", () => ({ saveMobilePreferences: {} }));

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: () => harness.savePreferences,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
  requireNativeView: () => null,
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => harness.navigation,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  class Value {
    setValue() {}
    stopAnimation() {}
  }
  let nodeTag = 0;
  return {
    AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
    AccessibilityInfo: {
      addEventListener: () => ({ remove: () => {} }),
      isReduceMotionEnabled: async () => false,
      setAccessibilityFocus: harness.focus,
    },
    // A row's root View is a distinct native node, so a focus handoff can be
    // traced to the row it lands on.
    findNodeHandle: (node?: { readonly tag?: number } | null) =>
      node == null ? null : (node.tag ?? 42),
    Animated: {
      Value,
      View: (props: { readonly children?: React.ReactNode }) =>
        React.createElement("div", null, props.children),
      spring: () => ({ start: () => {} }),
    },
    Pressable: (props: {
      readonly children?: React.ReactNode;
      readonly accessibilityLabel?: string;
      readonly accessibilityState?: { readonly selected?: boolean };
      readonly onPress?: () => void;
      readonly accessibilityActions?: ReadonlyArray<{ readonly name: string }>;
      readonly onAccessibilityAction?: (event: {
        readonly nativeEvent: { readonly actionName: string };
      }) => void;
    }) => {
      if (!props.accessibilityLabel) return React.createElement("div", null, props.children);
      const deleteAction = props.accessibilityActions?.some((action) => action.name === "delete")
        ? React.createElement("button", {
            "aria-label": props.accessibilityLabel + " delete",
            onClick: () => props.onAccessibilityAction?.({ nativeEvent: { actionName: "delete" } }),
          })
        : null;
      return React.createElement(
        React.Fragment,
        null,
        React.createElement(
          "button",
          {
            "aria-label": props.accessibilityLabel,
            "aria-pressed": props.accessibilityState?.selected,
            onClick: props.onPress,
            // Captures the exact closure of this render, so a test can invoke
            // an old press after the card under it changed.
            ref: (node: HTMLButtonElement | null) => {
              if (node) (node as HTMLButtonElement & { press?: () => void }).press = props.onPress;
            },
          },
          props.children,
        ),
        deleteAction,
      );
    },
    Platform: { OS: "ios" },
    useWindowDimensions: () => harness.dimensions,
    View: (props: {
      readonly children?: React.ReactNode;
      readonly ref?: unknown;
      readonly onLayout?: (event: {
        readonly nativeEvent: {
          readonly layout: { readonly width: number; readonly height: number };
        };
      }) => void;
    }) => {
      const node = React.useMemo(() => ({ tag: ++nodeTag }), []);
      // Refs attach during commit, before the parent's layout effects.
      React.useLayoutEffect(() => {
        harness.mounted.add(node.tag);
        const target = props.ref as
          | ((value: { readonly tag: number } | null) => void)
          | { current: { readonly tag: number } | null }
          | null
          | undefined;
        if (typeof target === "function") target(node);
        else if (target) target.current = node;
        return () => {
          harness.mounted.delete(node.tag);
          if (typeof target === "function") target(null);
          else if (target) target.current = null;
        };
      }, [node, props.ref]);
      if (props.onLayout) harness.onLayout = props.onLayout;
      return React.createElement("div", { "data-tag": String(node.tag) }, props.children);
    },
  };
});

vi.mock("react-native-gesture-handler", () => {
  const pan: Record<string, (value?: unknown) => unknown> = {};
  for (const method of [
    "enabled",
    "activeOffsetX",
    "failOffsetY",
    "runOnJS",
    "onBegin",
    "onStart",
    "onUpdate",
    "onFinalize",
  ]) {
    pan[method] = (value) => {
      if (typeof value === "function") harness.panHandlers[method] = value as never;
      return pan;
    };
  }
  return {
    Gesture: { Pan: () => pan },
    GestureDetector: (props: { readonly children?: React.ReactNode }) => props.children,
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: (props: { readonly name: unknown }) => {
    harness.symbols.push(props.name);
    return null;
  },
}));
vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});
vi.mock("../../connection/homePairing", () => ({
  home: { forgetHomeMac: vi.fn(), isHomePairingAvailable: () => harness.pairing },
  // Read live: the availability probe below depends on the current anchor.
  get PairingAnchor() {
    return harness.anchor;
  },
  readLocalNetworkAccess: () => harness.access,
}));
vi.mock("../../connection/pairing-command", () => ({
  isAppSharePairingAvailable: () => harness.scan,
}));
vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  isHomeMirrorAvailable: async () => harness.mirrorAvailable,
}));
vi.mock("./savedMacsNative", () => ({
  readSavedMacs: async () => {
    harness.reads += 1;
    if (harness.holdRead) return new Promise(() => {});
    if (harness.snapshot) return harness.snapshot;
    return harness.rows.length === 0
      ? { status: "ready", rows: [] }
      : { status: "ready", rows: harness.rows };
  },
}));
vi.mock("./terminalSelection", () => ({ launchTerminal: harness.launchTerminal }));
vi.mock("./DeviceArtwork", async () => {
  const React = await import("react");
  return { DeviceArtwork: () => React.createElement("div", { "data-artwork": "true" }) };
});
vi.mock("./SetupChecklistSection", async () => {
  const React = await import("react");
  return {
    SetupChecklistSection: (props: {
      readonly savedState?: string;
      readonly pairingAvailable?: boolean;
      readonly onOpenNetworkSettings?: () => void;
    }) =>
      React.createElement(
        "div",
        null,
        `Setup checklist (${props.savedState ?? "unknown"}, pairing:${String(props.pairingAvailable)})`,
        props.onOpenNetworkSettings
          ? React.createElement(
              "button",
              { onClick: props.onOpenNetworkSettings },
              "AppShare Network",
            )
          : null,
      ),
  };
});
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark" }),
}));

const studio = {
  macId: "0123456789ABCDEF",
  name: "Mac Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;
const mini = {
  macId: "ABCDEFGHJKMNPQRS",
  name: "Mac mini",
  source: "wifi",
  state: "saved",
  revision: "r2",
} as const;

const INSTRUCTION = "On your Mac, open AppShare → Pair Device… No account needed.";

// The section renders whatever empty action its parent supplies; the pairing
// decision that shapes it lives in ConnectionsRouteScreen and is tested there.
const EMPTY_ACTION = (
  <div>
    <button>Add Mac</button>
    <span>{INSTRUCTION}</span>
  </div>
);

async function setup(
  props: {
    readonly layout?: "grid" | "list";
    readonly query?: string;
    readonly tab?: "favorites" | "devices" | "windows";
    readonly favorites?: ReadonlySet<string>;
    readonly refreshVersion?: number;
    readonly onClearQuery?: () => void;
  } = {},
) {
  harness.symbols = [];
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const render = (next: typeof props) =>
    root.render(
      <SavedMacMirrorSection
        emptyAction={EMPTY_ACTION}
        onToggleFavorite={harness.toggleFavorite}
        {...next}
      />,
    );
  await act(async () => {
    render(props);
  });
  return {
    container,
    rerender: (next: typeof props) =>
      act(async () => {
        render(next);
      }),
    text: () => container.textContent ?? "",
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    labelled: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.rows = [];
  harness.snapshot = null;
  harness.reads = 0;
  harness.access = "unknown";
  harness.pairing = true;
  harness.scan = false;
  harness.anchor = null;
  harness.holdRead = false;
  harness.dimensions.width = 375;
  harness.dimensions.height = 667;
  harness.dimensions.fontScale = 1;
  harness.dimensions.scale = 2;
  harness.focused = true;
  harness.navigation.navigate.mockClear();
  harness.launchTerminal.mockClear();
  harness.mirrorAvailable = true;
  harness.savePreferences.mockReset();
  harness.toggleFavorite.mockClear();
  harness.focus.mockClear();
  harness.mounted.clear();
  harness.symbols = [];
  harness.onLayout = null;
  harness.panHandlers = {};
  vi.mocked(home.forgetHomeMac).mockReset();
  vi.mocked(confirm).mockReset();
});

it("shows one instruction and Add Mac immediately below Saved Macs when nothing is saved", async () => {
  using section = await setup();
  expect(section.text()).toContain("Saved Macs");
  // No status box and no recovery checklist ahead of the action.
  expect(section.text()).not.toContain("Setup checklist");
  expect(section.text()).not.toContain("No Macs saved on this device.");
  // The instruction appears exactly once.
  expect(section.text().split(INSTRUCTION)).toHaveLength(2);
  // Add Mac is the Saved Macs header's immediate next block, with the
  // instruction inside it.
  const header = [...section.container.firstElementChild!.children].find(
    (element) => element.textContent === "Saved Macs",
  );
  const action = header?.nextElementSibling;
  expect(action?.querySelector("button")?.textContent).toBe("Add Mac");
  expect(action?.textContent).toContain(INSTRUCTION);

  using searching = await setup({ query: "Studio" });
  expect(searching.button("Add Mac")).toBeNull();
  expect(searching.text()).not.toContain(INSTRUCTION);
});

it("shows the recovery checklist only when a step needs action", async () => {
  harness.access = "denied";
  using section = await setup();
  expect(section.text()).toContain("Setup checklist (ready, pairing:true)");
  expect(section.button("Add Mac")).not.toBeNull();
  expect(section.button("AppShare Network")).not.toBeNull();
});

it("shows the recovery checklist when pairing is unavailable on every route", async () => {
  harness.pairing = false;
  using section = await setup();
  expect(section.text()).toContain("Setup checklist (ready, pairing:false)");
});

(process.env.T3_MOBILE_TEST_PLATFORM === "android" ? it.skip : it)(
  "treats the network scanner as pairing available",
  async () => {
    harness.pairing = false;
    harness.scan = true;
    harness.anchor = {};
    using section = await setup();
    expect(section.text()).not.toContain("Setup checklist");
  },
);

it("links the checklist only to the existing AppShare Network settings page", async () => {
  harness.access = "denied";
  using section = await setup();
  section.button("AppShare Network")?.click();
  expect(harness.navigation.navigate).toHaveBeenCalledWith("SettingsAppShareNetwork");
});

it("hides the checklist once a Mac is saved or while searching", async () => {
  harness.rows = [studio];
  using saved = await setup();
  expect(saved.text()).not.toContain("Setup checklist");
  expect(saved.text()).toContain("Mac Studio");

  harness.rows = [];
  using searching = await setup({ query: "Studio" });
  expect(searching.text()).not.toContain("Setup checklist");
});

it("keeps a saved Mac visible by its own name and keeps search and favorites unchanged", async () => {
  harness.rows = [studio, mini];
  using section = await setup();
  expect(section.text()).toContain("Mac Studio");
  expect(section.text()).toContain("Mac mini");

  harness.rows = [studio, mini];
  using searched = await setup({ query: "studio" });
  expect(searched.text()).toContain("Mac Studio");
  expect(searched.text()).not.toContain("Mac mini");

  harness.rows = [studio, mini];
  using missing = await setup({ query: "MacBook" });
  expect(missing.text()).not.toContain("Mac Studio");
  expect(missing.text()).toContain("No saved Macs match");

  harness.rows = [studio, mini];
  using favorites = await setup({
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  expect(favorites.text()).toContain("Mac Studio");
  expect(favorites.text()).not.toContain("Mac mini");
});

it("runs each inline action on its own in both layouts and every tab", async () => {
  const rowKey = deviceFavoriteKey(studio);
  for (const layout of ["list", "grid"] as const) {
    for (const tab of ["devices", "favorites", "windows"] as const) {
      const rowLabel = tab === "windows" ? "Choose a window" : "Start screen mirror";
      const displayLabel = tab === "windows" ? "Mirror whole screen" : "Choose a window";
      const rowIntent = tab === "windows" ? "window" : "screen";
      const displayIntent = tab === "windows" ? "screen" : "window";
      // Favorites only lists Macs that are already favorited.
      const tabFavorites = tab === "favorites" ? new Set([rowKey]) : undefined;

      harness.rows = [studio];
      using row = await setup({ layout, tab, favorites: tabFavorites });
      // The native glyph for the display action follows the tab.
      expect(harness.symbols).toContainEqual(
        tab === "windows"
          ? { ios: "desktopcomputer", android: "desktop_windows" }
          : { ios: "macwindow", android: "window" },
      );
      // No More trigger: each action is its own sibling button after the row.
      expect(row.container.querySelector('[role="menu"]')).toBeNull();
      expect(row.labelled("More ways to open · Mac Studio")).toBeNull();
      const starLabel = tab === "favorites" ? "Remove from Favorites" : "Add to Favorites";
      expect(row.labelled("Open Terminal · Mac Studio")).not.toBeNull();
      expect(row.labelled(`${starLabel} · Mac Studio`)).not.toBeNull();
      expect(row.labelled(`${starLabel} · Mac Studio`)!.getAttribute("aria-pressed")).toBe(
        String(tab === "favorites"),
      );
      expect(row.labelled("Choose a window · Mac Studio")!.getAttribute("aria-pressed")).toBeNull();
      if (layout === "list" && tab === "devices") {
        // A narrow usable width drops the decorative artwork first, then still
        // keeps every action reachable when the group has to move below.
        expect(row.container.querySelectorAll("[data-artwork]")).toHaveLength(1);
        await act(async () => {
          harness.onLayout?.({ nativeEvent: { layout: { width: 320, height: 640 } } });
        });
        expect(row.container.querySelectorAll("[data-artwork]")).toHaveLength(0);
        await act(async () => {
          harness.onLayout?.({ nativeEvent: { layout: { width: 200, height: 640 } } });
        });
        expect(row.labelled("Choose a window · Mac Studio")).not.toBeNull();
        expect(row.labelled("Open Terminal · Mac Studio")).not.toBeNull();
        expect(row.labelled(`${starLabel} · Mac Studio`)).not.toBeNull();
      }
      await act(async () => row.labelled(`${rowLabel} · Mac Studio`)!.click());
      expect(harness.navigation.navigate).toHaveBeenCalledTimes(1);
      expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
        selection: expect.objectContaining({
          macId: studio.macId,
          revision: studio.revision,
          intent: rowIntent,
        }),
      });
      harness.navigation.navigate.mockClear();

      harness.rows = [studio];
      using display = await setup({ layout, tab, favorites: tabFavorites });
      await act(async () => display.labelled(`${displayLabel} · Mac Studio`)!.click());
      // Exactly one launch: the action does not bubble into the row press.
      expect(harness.navigation.navigate).toHaveBeenCalledTimes(1);
      expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
        selection: expect.objectContaining({
          macId: studio.macId,
          revision: studio.revision,
          intent: displayIntent,
        }),
      });
      harness.navigation.navigate.mockClear();

      harness.rows = [studio];
      using terminal = await setup({ layout, tab, favorites: tabFavorites });
      expect(harness.symbols).toContainEqual({ ios: "terminal", android: "terminal" });
      await act(async () => terminal.labelled("Open Terminal · Mac Studio")!.click());
      expect(harness.launchTerminal).toHaveBeenCalledOnce();
      expect(harness.navigation.navigate).not.toHaveBeenCalled();
      harness.launchTerminal.mockClear();

      // The star is independent of the launch actions and reverses.
      const startsFavorite = tab === "favorites";
      harness.rows = [studio];
      using star = await setup({ layout, tab, favorites: tabFavorites });
      expect(harness.symbols).toContainEqual(
        startsFavorite
          ? { ios: "star.fill", android: "star" }
          : { ios: "star", android: "star_border" },
      );
      await act(async () =>
        star
          .labelled(`${startsFavorite ? "Remove from Favorites" : "Add to Favorites"} · Mac Studio`)!
          .click(),
      );
      expect(harness.toggleFavorite).toHaveBeenLastCalledWith(studio);
      // Favoriting keeps the row; unfavoriting the last Favorites row replaces
      // it with the empty state and hands focus there.
      await star.rerender({
        layout,
        tab,
        favorites: startsFavorite ? new Set() : new Set([rowKey]),
      });
      if (startsFavorite) {
        expect(star.text()).toContain("No favorite Macs yet.");
        expect(harness.focus).toHaveBeenCalledOnce();
      } else {
        expect(star.labelled("Remove from Favorites · Mac Studio")).not.toBeNull();
        expect(harness.symbols).toContainEqual({ ios: "star.fill", android: "star" });
        expect(
          star.labelled("Remove from Favorites · Mac Studio")!.getAttribute("aria-pressed"),
        ).toBe("true");
        await act(async () => star.labelled("Remove from Favorites · Mac Studio")!.click());
        expect(harness.toggleFavorite).toHaveBeenCalledTimes(2);
      }
      harness.toggleFavorite.mockClear();
      harness.focus.mockClear();
    }
  }
});

it("ignores an inline action that went away when the card under it changed", async () => {
  harness.rows = [studio];
  using section = await setup({ tab: "devices" });
  const staleWindowPress = (section.labelled("Choose a window · Mac Studio") as CapturedButton)
    .press;
  expect(staleWindowPress).toBeDefined();
  // The card changes under a press that already captured its handler: on the
  // Windows tab the row itself chooses a window and the display button is
  // whole-screen Mirror.
  await section.rerender({ tab: "windows" });
  expect(section.labelled("Mirror whole screen · Mac Studio")).not.toBeNull();
  await act(async () => staleWindowPress!());
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  // The current button acts on the card as it is now.
  await act(async () => section.labelled("Mirror whole screen · Mac Studio")!.click());
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: studio.macId, intent: "screen" }),
  });
});

it("shows what is wrong on a card that cannot open, with no actions", async () => {
  harness.rows = [{ ...studio, source: "network", state: "re-pair-required" }];
  using network = await setup();
  expect(network.text()).toContain("Pair again to view.");
  expect(network.text()).toContain("Manage this Mac in AppShare Network.");
  expect(network.labelled("Start screen mirror · Mac Studio")).toBeNull();
  expect(network.labelled("Choose a window · Mac Studio")).toBeNull();
  expect(network.labelled("Open Terminal · Mac Studio")).toBeNull();
  expect(network.labelled("Add to Favorites · Mac Studio")).toBeNull();

  // A legacy pairing is viewable but has no terminal transport; the star is a
  // display preference and does not depend on either launch action.
  harness.rows = [{ ...mini, source: "legacy" }];
  using legacy = await setup();
  expect(legacy.labelled("Start screen mirror · Mac mini")).not.toBeNull();
  expect(legacy.labelled("Choose a window · Mac mini")).not.toBeNull();
  expect(legacy.labelled("Open Terminal · Mac mini")).toBeNull();
  expect(legacy.labelled("Add to Favorites · Mac mini")).not.toBeNull();

  // Viewing unavailable in this build: no launch buttons, but the saved Mac
  // still explains itself and can still be favorited.
  harness.mirrorAvailable = false;
  harness.rows = [studio];
  using unavailable = await setup();
  expect(unavailable.text()).toContain("Mac Studio");
  expect(unavailable.labelled("Start screen mirror · Mac Studio")).toBeNull();
  expect(unavailable.labelled("Choose a window · Mac Studio")).toBeNull();
  expect(unavailable.labelled("Open Terminal · Mac Studio")).toBeNull();
  expect(unavailable.labelled("Add to Favorites · Mac Studio")).not.toBeNull();
  expect(unavailable.text()).toContain("Viewing is unavailable in this build.");
});

it("draws nothing before the first read answers, and explains an unavailable read", async () => {
  harness.holdRead = true;
  using pending = await setup();
  // Missing is a transient frame, not a fact: no header flash, no claim.
  expect(pending.text()).toBe("");

  harness.holdRead = false;
  harness.snapshot = { status: "unavailable" };
  using unavailable = await setup();
  expect(unavailable.text()).toContain("Saved Macs");
  expect(unavailable.text()).toContain("Saved Macs aren’t available");
  expect(unavailable.text()).toContain("This device can’t read saved Macs.");
  expect(unavailable.text()).not.toContain("Setup checklist");
  expect(unavailable.button("Add Mac")).toBeNull();
});

it("explains an unavailable saved-Mac read on every tab", async () => {
  for (const tab of ["devices", "favorites", "windows"] as const) {
    harness.snapshot = { status: "unavailable" };
    using section = await setup({ tab });
    expect(section.text()).toContain("Saved Macs aren’t available");
    expect(section.text()).toContain("This device can’t read saved Macs.");
    expect(section.text()).not.toContain("Setup checklist");
  }
});

it("titles a locked read and keeps the unlock step without inventing an action", async () => {
  harness.snapshot = { status: "locked" };
  using section = await setup();
  expect(section.text()).toContain("Saved Macs are locked");
  expect(section.text()).toContain("Unlock this device to see saved Macs.");
  expect(section.button("Retry")).toBeNull();
  expect(section.button("Add Mac")).toBeNull();
});

it("titles an unreadable read and retries the existing read on demand", async () => {
  harness.snapshot = { status: "unreadable" };
  using section = await setup();
  expect(section.text()).toContain("Saved Macs couldn’t be read");
  const before = harness.reads;
  harness.snapshot = null;
  harness.rows = [studio];
  await act(async () => section.button("Retry")?.click());
  expect(harness.reads).toBeGreaterThan(before);
  expect(section.text()).toContain("Mac Studio");
});

it("names a favorites search miss as a favorite miss and offers Clear search", async () => {
  harness.rows = [studio];
  const onClearQuery = vi.fn();
  using section = await setup({ tab: "favorites", query: "studio", onClearQuery });
  expect(section.text()).toContain("No favorite Macs match");
  expect(section.text()).not.toContain("No saved Macs match");
  expect(section.button("Clear search")).not.toBeNull();
  await act(async () => section.button("Clear search")?.click());
  expect(onClearQuery).toHaveBeenCalledOnce();
});

it("keeps the saved miss copy on other tabs and clears the search on demand", async () => {
  harness.rows = [studio, mini];
  const onClearQuery = vi.fn();
  using section = await setup({ tab: "devices", query: "MacBook", onClearQuery });
  expect(section.text()).toContain("No saved Macs match");
  expect(section.text()).not.toContain("No favorite Macs match");
  expect(section.button("Clear search")).not.toBeNull();
  await act(async () => section.button("Clear search")?.click());
  expect(onClearQuery).toHaveBeenCalledOnce();

  harness.rows = [studio, mini];
  using favorites = await setup({
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  expect(favorites.text()).not.toContain("Clear search");
});

it("explains an empty Favorites or search even when no Mac is saved", async () => {
  const onClearQuery = vi.fn();
  using favorites = await setup({ tab: "favorites" });
  expect(favorites.text()).toContain("No favorite Macs yet.");
  expect(favorites.button("Clear search")).toBeNull();

  using searching = await setup({ query: "Studio", onClearQuery });
  expect(searching.text()).toContain("No saved Macs match “Studio”.");
  await act(async () => searching.button("Clear search")?.click());
  expect(onClearQuery).toHaveBeenCalledOnce();

  using favoriteSearch = await setup({ tab: "favorites", query: "Studio" });
  expect(favoriteSearch.text()).toContain("No favorite Macs match “Studio”.");

  // Windows explains what a window starts from and keeps the parent's one
  // Add Mac action instead of the Favorites copy.
  using windows = await setup({ tab: "windows" });
  expect(windows.text()).not.toContain("No favorite Macs yet.");
  expect(windows.text()).toContain("Add a Mac to choose one of its windows.");
  expect(windows.text()).toContain(INSTRUCTION);
  expect(windows.button("Add Mac")).not.toBeNull();

  // A Windows search miss is still a search, not first use.
  using windowsSearch = await setup({ tab: "windows", query: "Studio", onClearQuery });
  expect(windowsSearch.text()).toContain("No saved Macs match “Studio”.");
  expect(windowsSearch.text()).not.toContain("Add a Mac to choose one of its windows.");
  expect(windowsSearch.button("Add Mac")).toBeNull();

  // Devices keeps its onboarding: no Favorites copy, and the parent's Add Mac.
  using devices = await setup();
  expect(devices.text()).not.toContain("No favorite Macs yet.");
  expect(devices.button("Add Mac")).not.toBeNull();
});

it("forgets the display and quality through the reactive preferences command", async () => {
  harness.rows = [studio];
  vi.mocked(home.forgetHomeMac).mockResolvedValueOnce({ status: "forgotten" });
  vi.mocked(confirm).mockImplementationOnce(({ onConfirm }) => {
    void onConfirm();
  });
  vi.mocked(harness.savePreferences).mockResolvedValueOnce(AsyncResult.success({}));
  using section = await setup();
  expect(section.text()).toContain("Mac Studio");
  await act(async () => {
    section.labelled("Start screen mirror · Mac Studio delete")?.click();
  });
  expect(home.forgetHomeMac).toHaveBeenCalledWith(studio.macId, studio.revision);
  expect(harness.savePreferences).toHaveBeenCalledOnce();
  const input = vi.mocked(harness.savePreferences).mock.calls[0]?.[0] as {
    readonly transform: (current: {
      readonly mirrorLastDisplayByMac?: Readonly<Record<string, string>>;
      readonly mirrorQualityByMac?: Readonly<Record<string, Readonly<Record<string, number>>>>;
    }) => Record<string, unknown>;
  };
  expect(
    input.transform({
      mirrorLastDisplayByMac: { [studio.macId]: "d1", other: "d9" },
      mirrorQualityByMac: { [studio.macId]: { maxFPS: 120 }, other: { maxFPS: 60 } },
    }),
  ).toEqual({
    mirrorLastDisplayByMac: { other: "d9" },
    mirrorQualityByMac: { other: { maxFPS: 60 } },
  });
  expect(section.text()).toContain("Forgotten on this device.");
});

it("surfaces a preferences save failure instead of keeping a stale pick silently", async () => {
  harness.rows = [studio];
  vi.mocked(home.forgetHomeMac).mockResolvedValueOnce({ status: "forgotten" });
  vi.mocked(confirm).mockImplementationOnce(({ onConfirm }) => {
    void onConfirm();
  });
  vi.mocked(harness.savePreferences).mockResolvedValueOnce(
    AsyncResult.failure(Cause.fail(new Error("storage offline"))),
  );
  using section = await setup();
  await act(async () => {
    section.labelled("Start screen mirror · Mac Studio delete")?.click();
  });
  expect(harness.savePreferences).toHaveBeenCalledOnce();
  expect(section.text()).toContain("may linger");
});

const longName = "Studio editing workstation";
const longA = {
  macId: "0123456789ABCDEF",
  name: longName,
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;
const longB = {
  macId: "ABCDEFGHJKMNPQRS",
  name: longName,
  source: "wifi",
  state: "saved",
  revision: "r2",
} as const;

function spanTexts(container: HTMLElement): Array<string | null> {
  return [...container.querySelectorAll("span")].map((span) => span.textContent);
}

it("keeps duplicate Mac ordinals visible and stable across layout, tabs and type sizes", async () => {
  harness.rows = [longA, longB];
  for (const width of [375, 507]) {
    harness.dimensions.width = width;
    for (const layout of ["list", "grid"] as const) {
      using section = await setup({ layout });
      const texts = spanTexts(section.container);
      // The ordinal is its own visible slot, not the tail of a truncated name.
      expect(texts).toContain("· 1");
      expect(texts).toContain("· 2");
      expect(texts).not.toContain(`${longName} · 1`);
      // The complete spoken label still carries the ordinal.
      expect(section.labelled(`Start screen mirror · ${longName} · 1`)).not.toBeNull();
      expect(section.labelled(`Start screen mirror · ${longName} · 2`)).not.toBeNull();
      if (layout === "list") {
        expect(section.container.querySelectorAll("[data-artwork]")).toHaveLength(2);
      }
    }
  }

  // Accessibility type keeps the ordinals and gives their text the artwork's room.
  harness.dimensions.width = 375;
  harness.dimensions.fontScale = 3.1;
  using ax = await setup({ layout: "list" });
  expect(spanTexts(ax.container)).toContain("· 1");
  expect(spanTexts(ax.container)).toContain("· 2");
  expect(ax.container.querySelectorAll("[data-artwork]")).toHaveLength(0);

  // Favorites filters to the second Mac without renumbering it.
  harness.dimensions.fontScale = 1;
  using favorites = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(longB)]),
  });
  expect(spanTexts(favorites.container)).toContain("· 2");
  expect(spanTexts(favorites.container)).not.toContain("· 1");

  // Windows keeps the same ordinals and names the window action.
  using windows = await setup({ layout: "list", tab: "windows" });
  expect(spanTexts(windows.container)).toContain("· 1");
  expect(spanTexts(windows.container)).toContain("· 2");
  expect(windows.labelled(`Choose a window · ${longName} · 1`)).not.toBeNull();

  // Each action still reaches the Mac behind its ordinal.
  await act(async () => windows.labelled(`Choose a window · ${longName} · 2`)!.click());
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: longB.macId, intent: "window" }),
  });
});

it("keeps a filtered duplicate's stale press fenced and the survivor's ordinal", async () => {
  harness.rows = [longA, longB];
  using section = await setup({ layout: "list" });
  const staleWindowPress = (
    section.labelled(`Choose a window · ${longName} · 1`) as CapturedButton
  ).press;
  expect(staleWindowPress).toBeDefined();
  await section.rerender({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(longB)]),
  });
  // The surviving row keeps the ordinal it had before filtering.
  expect(spanTexts(section.container)).toContain("· 2");
  expect(spanTexts(section.container)).not.toContain("· 1");
  // A press captured from the hidden row cannot open it.
  await act(async () => staleWindowPress!());
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  // The visible row still opens its own Mac.
  await act(async () => section.labelled(`Start screen mirror · ${longName} · 2`)!.click());
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: longB.macId }),
  });
});

// ── Focused proof: focus return, Forget cancellation, swipe + inline actions ──

function tagOf(element: Element | null | undefined): number {
  const tag = element?.getAttribute("data-tag");
  expect(tag).toBeDefined();
  return Number(tag);
}

/** A row's root View is the nearest ancestor that also owns its swiped-open Forget action. */
function rowRoot(button: HTMLElement): HTMLElement {
  let element: HTMLElement | null = button;
  while (element) {
    const ownsTrash = [...element.querySelectorAll("button")].some((candidate) =>
      candidate.getAttribute("aria-label")?.startsWith("Forget ·"),
    );
    if (ownsTrash) return element;
    element = element.parentElement;
  }
  throw new Error("row root not found");
}

function focusedTag(): number {
  expect(harness.focus).toHaveBeenCalledOnce();
  return harness.focus.mock.calls[0]![0] as number;
}

type ConfirmRequest = {
  readonly title: string;
  readonly message: string;
  readonly onCancel?: () => void;
  readonly onConfirm: () => void | Promise<void>;
};

function confirmRequest(index = 0): ConfirmRequest {
  return vi.mocked(confirm).mock.calls[index]?.[0] as ConfirmRequest;
}

function panHandlers() {
  return harness.panHandlers as unknown as Record<string, ((event?: unknown) => void) | undefined>;
}

/** A third distinct pairing, so three Favorites rows never share a key. */
const macPro = {
  macId: "1111111111111111",
  name: "Mac Pro",
  source: "wifi",
  state: "saved",
  revision: "r3",
} as const;

/** Begin, drag and release one row's pan, as the gesture handler reports it. */
async function swipe(translationX: number) {
  await act(async () => {
    panHandlers().onBegin?.();
    panHandlers().onStart?.();
    panHandlers().onUpdate?.({ translationX });
    panHandlers().onFinalize?.();
  });
}

it("returns focus to the next Favorites row when the unfavorited row disappears", async () => {
  harness.rows = [studio, mini, macPro];
  using section = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([studio, mini, macPro].map(deviceFavoriteKey)),
  });
  const nextRow = rowRoot(section.labelled("Start screen mirror · Mac mini")!);
  await act(async () => section.labelled("Remove from Favorites · Mac Studio")!.click());
  expect(harness.toggleFavorite).toHaveBeenCalledWith(studio);
  await section.rerender({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(mini), deviceFavoriteKey(macPro)]),
  });
  const tag = focusedTag();
  expect(tag).toBe(tagOf(nextRow));
  expect(harness.mounted.has(tag)).toBe(true);
});

it("returns focus to the previous Favorites row when the last one disappears", async () => {
  harness.rows = [studio, mini];
  using section = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio), deviceFavoriteKey(mini)]),
  });
  const previousRow = rowRoot(section.labelled("Start screen mirror · Mac Studio")!);
  await act(async () => section.labelled("Remove from Favorites · Mac mini")!.click());
  await section.rerender({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  const tag = focusedTag();
  expect(tag).toBe(tagOf(previousRow));
  expect(harness.mounted.has(tag)).toBe(true);
});

it("moves focus to the empty Favorites message when the only favorite disappears", async () => {
  harness.rows = [studio];
  using section = await setup({
    layout: "list",
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  await act(async () => section.labelled("Remove from Favorites · Mac Studio")!.click());
  await section.rerender({ layout: "list", tab: "favorites", favorites: new Set() });
  expect(section.text()).toContain("No favorite Macs yet.");
  const message = [...section.container.querySelectorAll("span")].find(
    (span) => span.textContent === "No favorite Macs yet.",
  );
  const tag = focusedTag();
  expect(tag).toBe(tagOf(message?.closest("[data-tag]")));
  expect(harness.mounted.has(tag)).toBe(true);
});

it("leaves focus alone when the star does not remove the row", async () => {
  harness.rows = [studio];
  using section = await setup({
    layout: "list",
    tab: "devices",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  await act(async () => section.labelled("Remove from Favorites · Mac Studio")!.click());
  await section.rerender({ layout: "list", tab: "devices", favorites: new Set() });
  expect(harness.toggleFavorite).toHaveBeenCalledWith(studio);
  expect(harness.focus).not.toHaveBeenCalled();
  // Favoriting is equally quiet: the row was already there.
  await act(async () => section.labelled("Add to Favorites · Mac Studio")!.click());
  await section.rerender({
    layout: "list",
    tab: "devices",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  expect(harness.focus).not.toHaveBeenCalled();
});

it("keeps the Mac and reopens the way when a Forget confirmation is cancelled", async () => {
  harness.rows = [studio];
  using section = await setup();
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  expect(confirm).toHaveBeenCalledOnce();
  expect(confirmRequest().title).toBe("Forget on this device?");
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await act(async () => confirmRequest().onCancel?.());
  expect(section.text()).toContain("Mac Studio");
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  // The hold is released, so the same action asks again.
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  expect(confirm).toHaveBeenCalledTimes(2);
});

it("cannot forget through a cancelled prompt when the dialog answers late", async () => {
  harness.rows = [studio];
  vi.mocked(home.forgetHomeMac).mockResolvedValue({ status: "forgotten" });
  vi.mocked(harness.savePreferences).mockResolvedValue(AsyncResult.success({}));
  using section = await setup();
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  const cancelled = confirmRequest(0);
  await act(async () => cancelled.onCancel?.());
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  const current = confirmRequest(1);
  await act(async () => {
    await cancelled.onConfirm();
  });
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await act(async () => {
    await current.onConfirm();
  });
  expect(home.forgetHomeMac).toHaveBeenCalledWith(studio.macId, studio.revision);
});

it("keeps an open Forget confirmation through an unchanged discovery refresh", async () => {
  harness.rows = [studio];
  vi.mocked(home.forgetHomeMac).mockResolvedValue({ status: "forgotten" });
  vi.mocked(harness.savePreferences).mockResolvedValue(AsyncResult.success({}));
  using section = await setup({ refreshVersion: 1 });
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  const request = confirmRequest(0);
  harness.reads = 0;
  await section.rerender({ refreshVersion: 2 });
  expect(harness.reads).toBeGreaterThan(0);
  await act(async () => {
    await request.onConfirm();
  });
  expect(home.forgetHomeMac).toHaveBeenCalledOnce();
});

it("retires a Forget confirmation when the Saved Macs list really changed", async () => {
  harness.rows = [studio];
  using section = await setup({ refreshVersion: 1 });
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  const request = confirmRequest(0);
  harness.rows = [studio, mini];
  await section.rerender({ refreshVersion: 2 });
  await act(async () => {
    await request.onConfirm();
  });
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
});

it("asks before forgetting a swiped-open row and keeps it on cancel", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });
  await swipe(-60);
  await act(async () => section.labelled("Forget · Mac Studio")!.click());
  expect(confirm).toHaveBeenCalledOnce();
  expect(confirmRequest().message).toContain("Mac Studio");
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await act(async () => confirmRequest().onCancel?.());
  expect(section.text()).toContain("Mac Studio");
  // Cancelling closes the row, so its hidden Forget action is inert again.
  await act(async () => section.labelled("Forget · Mac Studio")!.click());
  expect(confirm).toHaveBeenCalledOnce();
});

it("settles a short swipe closed so the row's actions act immediately", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });
  await swipe(-20);
  // A new touch clears the swipe guard, as the pan gesture does on device.
  await act(async () => panHandlers().onBegin?.());
  await act(async () => section.labelled("Forget · Mac Studio")!.click());
  expect(confirm).not.toHaveBeenCalled();
  await act(async () => section.labelled("Open Terminal · Mac Studio")!.click());
  expect(harness.launchTerminal).toHaveBeenCalledOnce();
});

it("dismisses a swiped-open row before its inline actions and row press act", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });
  await swipe(-60);
  await act(async () => panHandlers().onBegin?.());
  await act(async () => section.labelled("Add to Favorites · Mac Studio")!.click());
  expect(harness.toggleFavorite).not.toHaveBeenCalled();
  await act(async () => panHandlers().onBegin?.());
  await act(async () => section.labelled("Add to Favorites · Mac Studio")!.click());
  expect(harness.toggleFavorite).toHaveBeenCalledOnce();

  await swipe(-60);
  await act(async () => panHandlers().onBegin?.());
  await act(async () => section.labelled("Start screen mirror · Mac Studio")!.click());
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  await act(async () => panHandlers().onBegin?.());
  await act(async () => section.labelled("Start screen mirror · Mac Studio")!.click());
  expect(harness.navigation.navigate).toHaveBeenCalledOnce();
});

it("holds the swipe while a Forget confirmation is open", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });
  await act(async () => section.labelled("Start screen mirror · Mac Studio delete")!.click());
  expect(confirm).toHaveBeenCalledOnce();
  await swipe(-60);
  await act(async () => section.labelled("Forget · Mac Studio")!.click());
  expect(confirm).toHaveBeenCalledOnce();
  await act(async () => confirmRequest().onCancel?.());
  await swipe(-60);
  await act(async () => section.labelled("Forget · Mac Studio")!.click());
  expect(confirm).toHaveBeenCalledTimes(2);
});

it("fences old presses after a revision change or blur and lets a revealed Forget dismiss first", async () => {
  // A replaced pairing revision retires every press captured from the old row.
  harness.rows = [studio];
  using section = await setup({ layout: "list", refreshVersion: 1 });
  const staleTerminalPress = (section.labelled("Open Terminal · Mac Studio") as CapturedButton)
    .press;
  const staleWindowPress = (section.labelled("Choose a window · Mac Studio") as CapturedButton)
    .press;
  expect(staleTerminalPress).toBeDefined();
  expect(staleWindowPress).toBeDefined();
  harness.rows = [{ ...studio, revision: "r9" }];
  await section.rerender({ layout: "list", refreshVersion: 2 });
  await act(async () => staleTerminalPress!());
  await act(async () => staleWindowPress!());
  expect(harness.launchTerminal).not.toHaveBeenCalled();
  expect(harness.navigation.navigate).not.toHaveBeenCalled();

  // Losing focus also fences a press that is already in flight.
  const whileFocused = section.labelled("Choose a window · Mac Studio")!;
  harness.focused = false;
  await act(async () => whileFocused.click());
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  harness.focused = true;
  harness.navigation.navigate.mockClear();

  // Swipe the row open: the first action tap only dismisses Forget.
  const pan = harness.panHandlers as unknown as Record<
    string,
    ((event?: unknown) => void) | undefined
  >;
  await act(async () => {
    pan.onBegin?.();
    pan.onStart?.();
    pan.onUpdate?.({ translationX: -60 });
    pan.onFinalize?.();
  });
  // A new touch clears the swipe guard, as the pan gesture does on device.
  await act(async () => pan.onBegin?.());
  const firstTap = section.labelled("Open Terminal · Mac Studio")!;
  await act(async () => firstTap.click());
  expect(harness.launchTerminal).not.toHaveBeenCalled();
  const secondTap = section.labelled("Open Terminal · Mac Studio")!;
  await act(async () => secondTap.click());
  expect(harness.launchTerminal).toHaveBeenCalledOnce();
});
