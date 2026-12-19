import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";
import { AsyncResult } from "effect/reactivity";
import * as Cause from "effect/Cause";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";
import { clearMacBusy, markMacBusy } from "../mirror/macBusy";
import { beginSavedMacIntent, deviceFavoriteKey, takeSavedMacIntent } from "./savedMacs";
import { home } from "../../connection/homePairing";
import { confirm } from "../../components/ui/Dialog";

const android = process.env.T3_MOBILE_TEST_PLATFORM === "android";

/** The Pressable mock keeps each render's exact onPress closure on the node. */
type CapturedButton = HTMLButtonElement & { readonly press?: () => void };

/** What Pressability passes to onPress: a touch release or a bare activation. */
type PressEvent = {
  readonly nativeEvent: {
    readonly changedTouches?: ReadonlyArray<{ readonly identifier: number }>;
    readonly identifier?: number;
    readonly touches?: ReadonlyArray<{ readonly identifier: number }>;
  };
};

const harness = vi.hoisted(() => ({
  rows: [] as Array<{
    macId: string;
    name: string;
    source: "wifi" | "network" | "legacy";
    state: "saved" | "re-pair-required";
    revision: string;
    peer?: string;
  }>,
  snapshot: null as null | { status: "locked" | "unreadable" | "unavailable" },
  reads: 0,
  /** Status reads and what each one answers; a held read resolves later. */
  peerReads: 0,
  peerOnline: null as ReadonlySet<string> | null,
  holdPeerRead: false,
  peerResolvers: [] as Array<(online: ReadonlySet<string> | null) => void>,
  access: "unknown" as "granted" | "denied" | "unknown",
  pairing: true,
  scan: false,
  anchor: null as unknown,
  /** The first read never answers: the section is in its missing state. */
  holdRead: false,
  dimensions: { width: 375, height: 667, fontScale: 1, scale: 2 },
  rtl: false,
  translations: [] as number[],
  /** Springs started: reduce motion on snaps with setValue instead. */
  springs: 0,
  focused: true,
  navigation: {
    isFocused: () => harness.focused,
    addListener: (event: string, callback: () => void) => {
      (harness.navigationListeners[event] ??= []).push(callback);
      return () => {};
    },
    navigate: vi.fn(),
  },
  navigationListeners: {} as Record<string, Array<() => void>>,
  launchTerminal: vi.fn(),
  mirrorAvailable: true,
  savePreferences: vi.fn(),
  toggleFavorite: vi.fn(),
  focus: vi.fn(),
  announce: vi.fn(),
  symbols: [] as Array<unknown>,
  onLayout: null as
    | null
    | ((event: {
        readonly nativeEvent: {
          readonly layout: { readonly width: number; readonly height: number };
        };
      }) => void),
  panHandlers: {} as Record<string, (...args: never[]) => void>,
  /** A finger is down: the next click is a touch release, not an activation. */
  touchHeld: false,
  /** The native sheet the Android menu presents, while it is mounted. */
  sheet: null as null | {
    readonly title: string;
    readonly closing?: boolean;
    readonly onClose: () => void;
    readonly onAndroidCloseRequest?: () => void;
  },
  /** The optional native module this build links; null is a build without it. */
  nativeModule: null as unknown,
  /** Whether the reduce-motion ask waits for a settle; the pending promise is kept here. */
  holdMotionAsk: false,
  pendingMotionAsk: null as {
    resolve: (enabled: boolean) => void;
    reject: (error: unknown) => void;
  } | null,
  /** The section's reduceMotionChanged callback while it is mounted. */
  motionListeners: [] as Array<(enabled: boolean) => void>,
}));

vi.mock("../../state/preferences", () => ({ saveMobilePreferences: {} }));

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: () => harness.savePreferences,
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => harness.nativeModule,
  requireNativeView: () => null,
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => harness.navigation,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  class Value {
    setValue(value?: number) {
      if (typeof value === "number") harness.translations.push(value);
    }
    stopAnimation() {}
  }
  let nodeTag = 0;
  return {
    AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
    AccessibilityInfo: {
      addEventListener: (event: string, listener: (enabled: boolean) => void) => {
        if (event !== "reduceMotionChanged") return { remove: () => {} };
        harness.motionListeners.push(listener);
        return {
          remove: () => {
            harness.motionListeners = harness.motionListeners.filter((entry) => entry !== listener);
          },
        };
      },
      isReduceMotionEnabled: () =>
        harness.holdMotionAsk
          ? new Promise<boolean>((resolve, reject) => {
              harness.pendingMotionAsk = { resolve, reject };
            })
          : Promise.resolve(false),
      setAccessibilityFocus: harness.focus,
      announceForAccessibility: harness.announce,
    },
    // A row's root View is a distinct native node, so a focus handoff can be
    // traced to the row it lands on.
    findNodeHandle: (node?: { readonly tag?: number } | null) =>
      node == null ? null : (node.tag ?? 42),
    // Read live so a test can flip direction before the next render.
    I18nManager: {
      get isRTL() {
        return harness.rtl;
      },
    },
    Animated: {
      Value,
      View: (props: { readonly children?: React.ReactNode }) =>
        React.createElement("div", null, props.children),
      spring: (_value: unknown, config: { readonly toValue?: number }) => ({
        start: () => {
          harness.springs += 1;
          // Record the settle target so a test sees the direction the row opens.
          if (typeof config.toValue === "number") harness.translations.push(config.toValue);
        },
      }),
    },
    Pressable: (props: {
      readonly children?:
        | React.ReactNode
        | ((state: { readonly pressed: boolean }) => React.ReactNode);
      readonly accessibilityLabel?: string;
      readonly accessibilityState?: { readonly selected?: boolean; readonly busy?: boolean };
      readonly onPressIn?: () => void;
      readonly onPress?: (event?: PressEvent) => void;
      readonly onLongPress?: () => void;
      readonly accessibilityActions?: ReadonlyArray<{ readonly name: string }>;
      readonly onAccessibilityAction?: (event: {
        readonly nativeEvent: { readonly actionName: string };
      }) => void;
    }) => {
      const children =
        typeof props.children === "function" ? props.children({ pressed: false }) : props.children;
      if (!props.accessibilityLabel) return React.createElement("div", null, children);
      const hasAction = (name: string) =>
        props.accessibilityActions?.some((action) => action.name === name) === true;
      const customAction = (name: string) =>
        React.createElement("button", {
          "aria-label": props.accessibilityLabel + " " + name,
          onClick: () => props.onAccessibilityAction?.({ nativeEvent: { actionName: name } }),
        });
      const deleteAction = hasAction("delete") ? customAction("delete") : null;
      const moreAction = hasAction("more") ? customAction("more") : null;
      const sendAction = hasAction("send-files") ? customAction("send-files") : null;
      const longPress = props.onLongPress
        ? React.createElement("button", {
            "aria-label": props.accessibilityLabel + " long press",
            onClick: () => props.onLongPress?.(),
          })
        : null;
      // Pressability hands onPress the gesture event of a touch release; its
      // onClick path for keyboard and screen-reader activation carries no
      // touch. The touch outlives any one node's render, so it lives on the
      // harness: a release after a rerender is still the same finger.
      const release = () => {
        const fromTouch = harness.touchHeld;
        harness.touchHeld = false;
        props.onPress?.(
          fromTouch
            ? { nativeEvent: { changedTouches: [{ identifier: 1 }], identifier: 1, touches: [] } }
            : { nativeEvent: {} },
        );
      };
      return React.createElement(
        React.Fragment,
        null,
        React.createElement(
          "button",
          {
            "aria-label": props.accessibilityLabel,
            "aria-busy": props.accessibilityState?.busy,
            "aria-pressed": props.accessibilityState?.selected,
            onClick: release,
            // The press lifecycle starts before the release, as on device.
            onMouseDown: () => {
              harness.touchHeld = true;
              props.onPressIn?.();
            },
            // The finger can lift without a press being delivered (a drag took
            // the responder); the touch still ends.
            onMouseUp: () => {
              harness.touchHeld = false;
            },
            // Captures the exact closure of this render, so a test can invoke
            // an old press after the card under it changed.
            ref: (node: HTMLButtonElement | null) => {
              if (node) (node as HTMLButtonElement & { press?: () => void }).press = props.onPress;
            },
          },
          children,
        ),
        deleteAction,
        moreAction,
        sendAction,
        longPress,
      );
    },
    Platform: {
      OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
    },
    ScrollView: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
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
        const target = props.ref as
          | ((value: { readonly tag: number } | null) => void)
          | { current: { readonly tag: number } | null }
          | null
          | undefined;
        if (typeof target === "function") target(node);
        else if (target) target.current = node;
        return () => {
          if (typeof target === "function") target(null);
          else if (target) target.current = null;
        };
      }, [node, props.ref]);
      if (props.onLayout) harness.onLayout = props.onLayout;
      return React.createElement("div", null, props.children);
    },
  };
});

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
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
  // Hover only feeds a pressable's hover tint; the swipe tests own the pan record.
  const hover: Record<string, () => unknown> = {};
  for (const method of [
    "manualActivation",
    "enabled",
    "cancelsTouchesInView",
    "runOnJS",
    "onBegin",
    "onFinalize",
  ]) {
    hover[method] = () => hover;
  }
  return {
    Gesture: { Pan: () => pan, Hover: () => hover },
    GestureDetector: (props: { readonly children?: React.ReactNode }) => props.children,
    PointerType: { MOUSE: "mouse", STYLUS: "stylus", TOUCH: "touch" },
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
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly numberOfLines?: number;
      readonly ellipsizeMode?: string;
      readonly allowFontScaling?: boolean;
    }) =>
      React.createElement(
        "span",
        {
          // Exposed so a test can see a line clamp without a real text layout.
          "data-number-of-lines": props.numberOfLines,
          "data-ellipsize": props.ellipsizeMode,
          "data-allow-font-scaling": props.allowFontScaling,
        },
        props.children,
      ),
  };
});
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/OverlayPortal", async () => {
  const React = await import("react");
  // The portal host lives at the app root, not in this section mount.
  return {
    OverlayPortal: (props: { readonly children?: React.ReactNode }) =>
      React.createElement(React.Fragment, null, props.children),
  };
});
vi.mock("../../components/ui/Sheet", async () => {
  const React = await import("react");
  return {
    // The native sheet owns presentation and dismissal; this stand-in keeps
    // its contract: `closing` starts the dismissal, and onClose reports it.
    Sheet: (props: {
      readonly title: string;
      readonly children?: React.ReactNode;
      readonly onClose: () => void;
      readonly closing?: boolean;
      readonly onAndroidCloseRequest?: () => void;
    }) => {
      harness.sheet = props;
      React.useEffect(() => {
        if (props.closing) props.onClose();
      }, [props.closing]);
      return React.createElement(
        "section",
        { "data-sheet": props.title },
        React.createElement("button", {
          "aria-label": `Close ${props.title}`,
          onClick: () => props.onAndroidCloseRequest?.(),
        }),
        React.createElement("button", {
          "aria-label": `Dismiss ${props.title}`,
          onClick: props.onClose,
        }),
        props.children,
      );
    },
  };
});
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
  canScanPairingCode: () => harness.anchor !== null && harness.scan,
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
  readSavedMacPeers: () => {
    harness.peerReads += 1;
    if (harness.holdPeerRead) return new Promise((resolve) => harness.peerResolvers.push(resolve));
    return Promise.resolve(harness.peerOnline);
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

/** Whether the row's action menu is open in this platform's presentation. */
const menuOpen = (container: HTMLElement) =>
  android
    ? container.querySelector("[data-sheet]") !== null
    : container.querySelector('button[aria-label="Cancel"]') !== null;

afterEach(() => {
  clearMacBusy(studio.macId);
  clearMacBusy(mini.macId);
  harness.rows = [];
  harness.snapshot = null;
  harness.reads = 0;
  harness.peerReads = 0;
  harness.peerOnline = null;
  harness.holdPeerRead = false;
  harness.peerResolvers = [];
  harness.access = "unknown";
  harness.pairing = true;
  harness.scan = false;
  harness.anchor = null;
  harness.holdRead = false;
  harness.dimensions.width = 375;
  harness.dimensions.height = 667;
  harness.dimensions.fontScale = 1;
  harness.dimensions.scale = 2;
  harness.rtl = false;
  harness.translations = [];
  harness.springs = 0;
  harness.focused = true;
  harness.navigationListeners = {};
  harness.navigation.navigate.mockClear();
  harness.launchTerminal.mockClear();
  harness.mirrorAvailable = true;
  harness.savePreferences.mockReset();
  harness.toggleFavorite.mockClear();
  harness.focus.mockClear();
  harness.symbols = [];
  harness.onLayout = null;
  harness.panHandlers = {};
  harness.touchHeld = false;
  harness.holdMotionAsk = false;
  harness.pendingMotionAsk = null;
  harness.motionListeners = [];
  harness.sheet = null;
  vi.mocked(home.forgetHomeMac).mockReset();
  vi.mocked(confirm).mockReset();
  takeSavedMacIntent();
});

it("selects a Mac into a split detail at regular width instead of leaving the list", async () => {
  harness.rows = [studio];
  harness.dimensions.width = 1024;
  harness.dimensions.height = 768;
  using section = await setup({ layout: "grid" });

  await act(async () => section.labelled("Start screen mirror · Mac Studio")!.click());
  // The press fills the detail column; it does not push the Mirror route.
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  // The detail repeats no artwork and no all-caps section header; it lists the
  // same named actions as the More menu.
  expect(section.text()).not.toContain("Windows");
  expect(section.text()).not.toContain("Select a Mac to see its details.");
  expect(section.labelled("Open Terminal")).not.toBeNull();
  expect(section.labelled("Add to Favorites")).not.toBeNull();
  expect(section.labelled("Forget")).not.toBeNull();

  await act(async () => section.labelled("Start screen mirror")!.click());
  expect(harness.navigation.navigate).toHaveBeenCalledTimes(1);
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: studio.macId, intent: "screen" }),
  });
});

it("keeps the card press navigating on a phone", async () => {
  harness.rows = [studio];
  harness.dimensions.width = 375;
  harness.dimensions.height = 667;
  using section = await setup({ layout: "grid" });

  await act(async () => section.labelled("Start screen mirror · Mac Studio")!.click());
  expect(harness.navigation.navigate).toHaveBeenCalledTimes(1);
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: studio.macId, intent: "screen" }),
  });
});

it("reveals the saved Mac a pairing error names", async () => {
  harness.rows = [studio, mini];
  beginSavedMacIntent({ kind: "show", macId: mini.macId, revision: mini.revision });
  using _section = await setup({ layout: "grid" });
  // The row opens its Forget panel, the same reveal a swipe gives.
  expect(harness.translations).toContain(-80);
});

it("names a stale pairing the same way Mirror does", async () => {
  harness.rows = [{ ...studio, state: "re-pair-required" }];
  using section = await setup({ layout: "grid" });
  expect(section.text()).toContain("Forget the old pairing on this device, then pair again.");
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

it("treats the network scanner as pairing available", async () => {
  harness.pairing = false;
  harness.scan = true;
  harness.anchor = {};
  using section = await setup();
  expect(section.text()).not.toContain("Setup checklist");
});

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
          .labelled(
            `${startsFavorite ? "Remove from Favorites" : "Add to Favorites"} · Mac Studio`,
          )!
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

it("drops a held press when the tab or intent under it changes", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list", tab: "devices" });
  const hold = async (label: string) => {
    const node = section.labelled(label);
    expect(node).not.toBeNull();
    await act(async () => {
      node!.dispatchEvent(new MouseEvent("mousedown", { bubbles: true }));
    });
  };
  const release = async (label: string) => {
    const node = section.labelled(label);
    expect(node).not.toBeNull();
    await act(async () => node!.click());
  };

  // A held display action is the same Pressable after the tab switches, so
  // React Native would deliver its whole-screen handler on release.
  await hold("Choose a window · Mac Studio");
  await section.rerender({ layout: "list", tab: "windows" });
  expect(section.labelled("Mirror whole screen · Mac Studio")).not.toBeNull();
  await release("Mirror whole screen · Mac Studio");
  expect(harness.navigation.navigate).not.toHaveBeenCalled();

  // The row press is fenced the same way: Choose a window became Start screen mirror.
  await hold("Choose a window · Mac Studio");
  await section.rerender({ layout: "list", tab: "devices" });
  await release("Start screen mirror · Mac Studio");
  expect(harness.navigation.navigate).not.toHaveBeenCalled();

  // A press that begins and ends on one action still runs that action.
  await hold("Choose a window · Mac Studio");
  await release("Choose a window · Mac Studio");
  expect(harness.navigation.navigate).toHaveBeenCalledOnce();
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: studio.macId, intent: "window" }),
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

it("shows Online now only for the row's own peer and clears when the read says otherwise", async () => {
  vi.useFakeTimers();
  try {
    harness.rows = [{ ...studio, source: "network", peer: "peer-one" }];
    harness.peerOnline = new Set(["peer-one"]);
    using section = await setup();
    // The first read runs as soon as the list has a peer row.
    expect(harness.peerReads).toBe(1);
    expect(section.text()).toContain("Online now");

    // A later read replaces the set whole; another peer is not this row.
    harness.peerOnline = new Set(["peer-two"]);
    await act(async () => {
      vi.advanceTimersByTime(15_000);
    });
    expect(harness.peerReads).toBe(2);
    expect(section.text()).not.toContain("Online now");

    // Presence returns when the row's own peer is listed again.
    harness.peerOnline = new Set(["peer-one"]);
    await act(async () => {
      vi.advanceTimersByTime(15_000);
    });
    expect(section.text()).toContain("Online now");

    // A failed read or a stopped engine clears; it never claims Offline.
    harness.peerOnline = null;
    await act(async () => {
      vi.advanceTimersByTime(15_000);
    });
    expect(section.text()).not.toContain("Online now");
    expect(section.text()).not.toContain("Offline");
  } finally {
    vi.useRealTimers();
  }
});

it("shows In use on the card and its window button while the Mac is busy", async () => {
  harness.rows = [studio];
  markMacBusy(studio.macId);
  using section = await setup();

  expect(section.text()).toContain("In use");
  const busyButton = section.labelled("In use · Mac Studio");
  expect(busyButton).not.toBeNull();
  expect(busyButton!.getAttribute("aria-busy")).toBe("true");
  // The busy card no longer claims the ordinary picker label.
  expect(section.labelled("Choose a window · Mac Studio")).toBeNull();

  // The Mac freed up: the card and the button go back to their own names.
  await act(async () => clearMacBusy(studio.macId));
  expect(section.text()).not.toContain("In use");
  expect(section.labelled("Choose a window · Mac Studio")).not.toBeNull();
});

it("reads status only while the list has a peer row, and stops on blur", async () => {
  vi.useFakeTimers();
  try {
    harness.rows = [{ ...studio, source: "network" }];
    using _noPeer = await setup();
    expect(harness.peerReads).toBe(0);
    await act(async () => {
      vi.advanceTimersByTime(30_000);
    });
    expect(harness.peerReads).toBe(0);

    harness.rows = [{ ...studio, source: "network", peer: "peer-one" }];
    using _withPeer = await setup();
    expect(harness.peerReads).toBe(1);
    await act(async () => {
      vi.advanceTimersByTime(15_000);
    });
    expect(harness.peerReads).toBe(2);

    harness.focused = false;
    await act(async () => {
      for (const listener of harness.navigationListeners.blur ?? []) listener();
    });
    await act(async () => {
      vi.advanceTimersByTime(30_000);
    });
    expect(harness.peerReads).toBe(2);
  } finally {
    vi.useRealTimers();
  }
});

it("drops a status reply that outlived blur and a newer read", async () => {
  harness.rows = [{ ...studio, source: "network", peer: "peer-one" }];
  harness.holdPeerRead = true;
  using section = await setup();
  expect(harness.peerReads).toBe(1);

  // Blur clears the list and retires the pending read.
  harness.focused = false;
  await act(async () => {
    for (const listener of harness.navigationListeners.blur ?? []) listener();
  });
  // Focus brings the rows back and starts a fresh read.
  harness.focused = true;
  await act(async () => {
    for (const listener of harness.navigationListeners.focus ?? []) listener();
  });
  expect(section.text()).toContain("Mac Studio");
  expect(harness.peerReads).toBe(2);

  // The first reply arrives late: it must not light the row.
  await act(async () => {
    harness.peerResolvers.shift()?.(new Set(["peer-one"]));
  });
  expect(section.text()).not.toContain("Online now");

  // The reply for the current read does.
  await act(async () => {
    harness.peerResolvers.shift()?.(new Set(["peer-one"]));
  });
  expect(section.text()).toContain("Online now");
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

it("forgets the display, quality and Fit/Fill through the reactive preferences command", async () => {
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
      readonly mirrorZoomModeByMac?: Readonly<Record<string, "fit" | "fill">>;
    }) => Record<string, unknown>;
  };
  expect(
    input.transform({
      mirrorLastDisplayByMac: { [studio.macId]: "d1", other: "d9" },
      mirrorQualityByMac: { [studio.macId]: { maxFPS: 120 }, other: { maxFPS: 60 } },
      mirrorZoomModeByMac: { [studio.macId]: "fill", other: "fit" },
    }),
  ).toEqual({
    mirrorLastDisplayByMac: { other: "d9" },
    mirrorQualityByMac: { other: { maxFPS: 60 } },
    mirrorZoomModeByMac: { other: "fit" },
  });
  expect(section.text()).toContain("Forgotten on this device.");
  // iOS ignores the live region, so the same line is announced once there;
  // Android leaves it to the region and must not speak it twice.
  if (process.env.T3_MOBILE_TEST_PLATFORM === "android") {
    expect(harness.announce).not.toHaveBeenCalled();
  } else {
    expect(harness.announce).toHaveBeenCalledExactlyOnceWith("Forgotten on this device.");
  }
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

it("wraps a grid tile's name and status at accessibility type instead of clamping them", async () => {
  const spanByText = (container: HTMLElement, text: string) =>
    [...container.querySelectorAll("span")].find((span) => span.textContent === text) ?? null;

  harness.rows = [longA];
  harness.dimensions.fontScale = 3.1;
  using ax = await setup({ layout: "grid" });
  const axName = spanByText(ax.container, longName);
  const axStatus = spanByText(ax.container, "Saved on this device");
  expect(axName).not.toBeNull();
  expect(axStatus).not.toBeNull();
  // No line clamp and no opt-out of the system text size: the full name wraps.
  expect(axName!.hasAttribute("data-number-of-lines")).toBe(false);
  expect(axStatus!.hasAttribute("data-number-of-lines")).toBe(false);
  expect(axName!.getAttribute("data-allow-font-scaling")).not.toBe("false");
  // The spoken label is the row's, unchanged.
  expect(ax.labelled(`Start screen mirror · ${longName}`)).not.toBeNull();

  // The default size keeps the tile's two-line name.
  harness.dimensions.fontScale = 1;
  using normal = await setup({ layout: "grid" });
  expect(spanByText(normal.container, longName)?.getAttribute("data-number-of-lines")).toBe("2");
  // A clamped name gives way at its tail: never a mid-word "AppSha...c Studio".
  expect(spanByText(normal.container, longName)?.getAttribute("data-ellipsize")).toBe("tail");

  // List rows keep their own clamps at the same accessibility size.
  harness.dimensions.fontScale = 3.1;
  using list = await setup({ layout: "list" });
  expect(spanByText(list.container, longName)?.getAttribute("data-number-of-lines")).toBe("2");
  expect(spanByText(list.container, longName)?.getAttribute("data-ellipsize")).toBe("tail");
});

it("keeps a filtered duplicate's stale press fenced and the survivor's ordinal", async () => {
  harness.rows = [longA, longB];
  using section = await setup({ layout: "list" });
  const staleWindowPress = (section.labelled(`Choose a window · ${longName} · 1`) as CapturedButton)
    .press;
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

async function swipeRow(translationX: number) {
  const pan = harness.panHandlers as unknown as Record<
    string,
    ((event?: unknown) => void) | undefined
  >;
  await act(async () => {
    pan.onBegin?.();
    pan.onStart?.();
    pan.onUpdate?.({ translationX });
    pan.onFinalize?.();
  });
}

it("mirrors the swipe direction and translation in RTL for list and grid", async () => {
  harness.rows = [studio];
  for (const layout of ["list", "grid"] as const) {
    for (const rtl of [true, false]) {
      harness.rtl = rtl;
      harness.translations = [];
      const section = await setup({ layout });
      // A rightward drag opens in RTL; a leftward drag opens in LTR.
      await swipeRow(rtl ? 60 : -60);
      // 80 is the Forget panel width, so open settles +80 in RTL, -80 in LTR.
      expect(harness.translations.at(-1)).toBe(rtl ? 80 : -80);
      await section[Symbol.dispose]();
    }
  }
});

it("stays at reduce-motion off with no unhandled rejection when the motion ask rejects", async () => {
  const unhandled: unknown[] = [];
  const onUnhandled = (reason: unknown) => {
    unhandled.push(reason);
  };
  process.on("unhandledRejection", onUnhandled);
  const flush = async () => {
    await act(async () => {
      await Promise.resolve();
      await new Promise((resolve) => setImmediate(resolve));
    });
  };
  harness.rows = [studio];
  harness.holdMotionAsk = true;
  harness.translations = [];
  let section: Awaited<ReturnType<typeof setup>> | null = null;
  try {
    section = await setup({ layout: "list" });
    // The system will not answer: the section still renders and animates.
    await flush();
    expect(section.text()).toContain("Saved Macs");
    await swipeRow(-60);
    expect(harness.translations.at(-1)).toBe(-80);
    expect(harness.motionListeners).toHaveLength(1);

    // The rejection lands while mounted: no unhandled rejection escapes.
    await act(async () => {
      harness.pendingMotionAsk!.reject(new Error("unavailable"));
      await flush();
    });
    expect(unhandled).toEqual([]);
    expect(section.text()).toContain("Saved Macs");
    await swipeRow(60);
    expect(harness.translations.at(-1)).toBe(0);
  } finally {
    await section?.[Symbol.dispose]();
    process.off("unhandledRejection", onUnhandled);
  }
  expect(harness.motionListeners).toHaveLength(0);

  // A rejection that lands after unmount is quiet too.
  harness.holdMotionAsk = true;
  const unmounted = await setup({ layout: "list" });
  expect(harness.motionListeners).toHaveLength(1);
  const lateAsk = harness.pendingMotionAsk!;
  await unmounted[Symbol.dispose]();
  expect(harness.motionListeners).toHaveLength(0);
  await act(async () => {
    lateAsk.reject(new Error("unavailable"));
    await flush();
  });
  expect(unhandled).toEqual([]);
});

it("a reduceMotionChanged event still updates the section after a rejected motion ask", async () => {
  harness.rows = [studio];
  harness.holdMotionAsk = true;
  harness.translations = [];
  using section = await setup({ layout: "list" });
  await act(async () => {
    harness.pendingMotionAsk!.reject(new Error("unavailable"));
    await Promise.resolve();
  });
  harness.springs = 0;
  await swipeRow(-40);
  // The unanswered ask left the preference at reduce-motion off: the row springs open.
  expect(harness.translations.at(-1)).toBe(-80);
  expect(harness.springs).toBeGreaterThan(0);
  const listener = harness.motionListeners.at(-1);
  expect(listener).toBeDefined();
  await act(async () => listener!(true));
  // With reduce motion on, the row snaps back with no spring.
  harness.springs = 0;
  await swipeRow(-40);
  expect(harness.springs).toBe(0);
});

it("a resolved motion ask turning reduce motion on snaps the row with no spring", async () => {
  harness.rows = [studio];
  harness.holdMotionAsk = true;
  harness.translations = [];
  using section = await setup({ layout: "list" });
  await act(async () => {
    harness.pendingMotionAsk!.resolve(true);
    await Promise.resolve();
  });
  expect(section.text()).toContain("Saved Macs");
  harness.springs = 0;
  await swipeRow(-40);
  // The resolved answer turns reduce motion on: the row opens without a spring.
  expect(harness.translations.at(-1)).toBe(-80);
  expect(harness.springs).toBe(0);
});

it("keeps the row closed and never forgets when the drag opposes the reading direction", async () => {
  harness.rows = [studio];
  harness.rtl = true;
  harness.translations = [];
  const section = await setup({ layout: "list" });
  // In RTL a leftward drag points away from the trailing Forget panel.
  await swipeRow(-60);
  expect(harness.translations.at(-1)).toBe(0);
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await section[Symbol.dispose]();
});

it("cancels a Network row's press on a short drag and keeps a later non-touch activation", async () => {
  // A Network Mac cannot swipe (no Forget), but its Terminal action must still
  // lose to a drag: 16 pt is past the 10 pt activation, so this is not a tap.
  // The action is the same Pressable in both layouts.
  for (const layout of ["list", "grid"] as const) {
    harness.rows = [{ ...studio, source: "network" }];
    harness.launchTerminal.mockClear();
    const section = await setup({ layout });
    const pan = harness.panHandlers as unknown as Record<
      string,
      ((event?: unknown) => void) | undefined
    >;
    const drag = async () => {
      await act(async () => {
        pan.onBegin?.();
        pan.onStart?.();
        pan.onUpdate?.({ translationX: -16 });
        pan.onFinalize?.();
      });
    };
    const terminal = () => section.labelled("Open Terminal · Mac Studio")!;

    // If the terminated touch's release is delivered late, it is still the same
    // finger and must lose to the drag.
    await act(async () => terminal().dispatchEvent(new MouseEvent("mousedown", { bubbles: true })));
    await drag();
    await act(async () => terminal().click());
    expect(harness.launchTerminal).not.toHaveBeenCalled();

    // The drag took the responder, so a touch that delivers no onPress at all
    // leaves its press intent and the swipe guard held when the finger lifts.
    await act(async () => terminal().dispatchEvent(new MouseEvent("mousedown", { bubbles: true })));
    await drag();
    await act(async () => terminal().dispatchEvent(new MouseEvent("mouseup", { bubbles: true })));
    // The first non-touch click has no finger behind it: it retires the held
    // intent and the guard, and reaches Terminal.
    await act(async () => terminal().click());
    expect(harness.launchTerminal).toHaveBeenCalledOnce();
    await section[Symbol.dispose]();
  }
});

it("opens every row action from a long press and keeps Forget behind its confirmation", async () => {
  harness.rows = [studio];
  vi.mocked(home.forgetHomeMac).mockResolvedValueOnce({ status: "forgotten" });
  vi.mocked(harness.savePreferences).mockResolvedValueOnce(AsyncResult.success({}));
  let confirmed: (() => void) | null = null;
  vi.mocked(confirm).mockImplementationOnce((request) => {
    confirmed = request.onConfirm;
  });
  using section = await setup({ layout: "list" });

  // Nothing is revealed until the row is asked for its actions.
  expect(section.labelled("Forget")).toBeNull();
  await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
  // Every action the row has is named in the menu. The card moves focus into
  // itself; the Android sheet is a native presentation that owns focus.
  if (!android) expect(harness.focus).toHaveBeenCalledOnce();
  expect(section.labelled("Start screen mirror")).not.toBeNull();
  expect(section.labelled("Open Terminal")).not.toBeNull();
  expect(section.labelled("Add to Favorites")).not.toBeNull();
  expect(menuOpen(section.container)).toBe(true);

  await act(async () => section.labelled("Forget")?.click());
  // The menu closes and the confirmation opens; the pairing is still there.
  expect(menuOpen(section.container)).toBe(false);
  expect(confirm).toHaveBeenCalledOnce();
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await act(async () => {
    await confirmed?.();
  });
  expect(home.forgetHomeMac).toHaveBeenCalledWith(studio.macId, studio.revision);
});

it("gives a Network row its menu without a Forget", async () => {
  harness.rows = [{ ...studio, source: "network" }];
  using section = await setup();

  // The row's spoken name carries its Network notice, and the long press rides on it.
  await act(async () =>
    section
      .labelled("Start screen mirror · Mac Studio Manage this Mac in AppShare Network. long press")
      ?.click(),
  );
  expect(section.labelled("Open Terminal")).not.toBeNull();
  expect(section.labelled("Add to Favorites")).not.toBeNull();
  // A Network Mac is managed in AppShare Network, so the row cannot remove it.
  expect(section.labelled("Forget")).toBeNull();
});

it("keeps Forget for a legacy pairing row", async () => {
  // A legacy row is a real shape (Apple, no peer) and only the Network source
  // may hide Forget. A wifi row carrying a peer is not: the list parser refuses it.
  harness.rows = [{ ...studio, source: "legacy" }];
  vi.mocked(home.forgetHomeMac).mockResolvedValueOnce({ status: "forgotten" });
  vi.mocked(harness.savePreferences).mockResolvedValueOnce(AsyncResult.success({}));
  let confirmed: (() => void) | null = null;
  vi.mocked(confirm).mockImplementationOnce((request) => {
    confirmed = request.onConfirm;
  });
  using section = await setup({ layout: "list" });

  await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
  await act(async () => section.labelled("Forget")?.click());
  expect(home.forgetHomeMac).not.toHaveBeenCalled();
  await act(async () => {
    await confirmed?.();
  });
  expect(home.forgetHomeMac).toHaveBeenCalledWith(studio.macId, studio.revision);
});

it("opens the same menu from the More actions action and closes it without an action", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });

  await act(async () => section.labelled("Start screen mirror · Mac Studio more")?.click());
  expect(menuOpen(section.container)).toBe(true);

  harness.focus.mockClear();
  if (android) {
    // Back and a tap outside are the native sheet's own dismissal.
    await act(async () => section.labelled("Dismiss Mac Studio")?.click());
  } else {
    await act(async () => section.labelled("Cancel")?.click());
  }
  expect(menuOpen(section.container)).toBe(false);
  // Focus goes back to the row the menu belonged to, not nowhere.
  expect(harness.focus).toHaveBeenCalledOnce();
  // Dismissing is not choosing: no row action ran.
  expect(harness.navigation.navigate).not.toHaveBeenCalled();
  expect(harness.toggleFavorite).not.toHaveBeenCalled();
  expect(confirm).not.toHaveBeenCalled();
});

it("retires the menu when the tab under it changes", async () => {
  harness.rows = [studio];
  using section = await setup({ layout: "list" });

  await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
  expect(menuOpen(section.container)).toBe(true);

  await section.rerender({ layout: "list", tab: "windows" });
  expect(menuOpen(section.container)).toBe(false);
  expect(section.labelled("Choose a window · Mac Studio")).not.toBeNull();
});

it("offers Send files only when the build can open a run, from the menu and the custom action", async () => {
  harness.rows = [studio];
  harness.nativeModule = null;
  {
    using section = await setup({ layout: "list" });
    await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
    // A build without openHomeFiles gets no dead entry.
    expect(section.labelled("Send files…")).toBeNull();
    expect(menuOpen(section.container)).toBe(true);
  }

  harness.nativeModule = {
    openHomeFiles: vi.fn(),
    pickHomeFiles: vi.fn(),
    removeHomeFile: vi.fn(),
    sendHomeFiles: vi.fn(),
    stopHomeFiles: vi.fn(),
    closeHomeFiles: vi.fn(),
    addListener: vi.fn(() => ({ remove: vi.fn() })),
  };
  {
    using section = await setup({ layout: "list" });
    await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
    expect(section.labelled("Send files…")).not.toBeNull();
    await act(async () => section.labelled("Send files…")?.click());
    expect(harness.navigation.navigate).toHaveBeenCalledOnce();
    const [, params] = harness.navigation.navigate.mock.calls[0] ?? [];
    expect(harness.navigation.navigate.mock.calls[0]?.[0]).toBe("SendFiles");
    expect(params.selection).toMatchObject({
      macId: studio.macId,
      revision: studio.revision,
      name: studio.name,
    });
    expect(typeof params.selection.owner).toBe("number");
  }

  harness.navigation.navigate.mockClear();
  {
    using section = await setup({ layout: "list" });
    // The same entry for a screen reader, without opening the menu.
    const custom = section.labelled("Start screen mirror · Mac Studio send-files");
    expect(custom).not.toBeNull();
    await act(async () => custom?.click());
    expect(harness.navigation.navigate).toHaveBeenCalledOnce();
    expect(harness.navigation.navigate.mock.calls[0]?.[0]).toBe("SendFiles");
  }
});

it("offers the same actions from the Saved Mac detail and its More menu", async () => {
  harness.rows = [studio];
  harness.dimensions.width = 1024;
  harness.dimensions.height = 768;
  harness.nativeModule = {
    openHomeFiles: vi.fn(),
    pickHomeFiles: vi.fn(),
    removeHomeFile: vi.fn(),
    sendHomeFiles: vi.fn(),
    stopHomeFiles: vi.fn(),
    closeHomeFiles: vi.fn(),
    addListener: vi.fn(() => ({ remove: vi.fn() })),
  };
  const expected = [
    "Start screen mirror",
    "Open Terminal",
    "Send files…",
    "Add to Favorites",
    "Forget",
  ] as const;
  const actionLabels = (scope: ParentNode | null | undefined) =>
    scope
      ? [...scope.querySelectorAll("button[aria-label]")]
          .map((button) => button.getAttribute("aria-label") ?? "")
          .filter((label) => (expected as readonly string[]).includes(label))
      : null;

  using section = await setup({ layout: "grid" });
  // The split detail lists every action as a plain row.
  await act(async () => section.labelled("Start screen mirror · Mac Studio")!.click());
  expect(actionLabels(section.container)).toEqual(expected);
  // The More menu presents the same list in this platform's own idiom:
  // Android's native sheet, iOS's in-window card.
  await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
  const menuScope = android
    ? section.container.querySelector("[data-sheet]")
    : (section.labelled("Cancel")?.parentElement ?? null);
  expect(actionLabels(menuScope)).toEqual(expected);
  harness.nativeModule = null;
});

it.skipIf(!android)("runs each action id exactly once through the native sheet", async () => {
  harness.rows = [studio];
  harness.nativeModule = {
    openHomeFiles: vi.fn(),
    pickHomeFiles: vi.fn(),
    removeHomeFile: vi.fn(),
    sendHomeFiles: vi.fn(),
    stopHomeFiles: vi.fn(),
    closeHomeFiles: vi.fn(),
    addListener: vi.fn(() => ({ remove: vi.fn() })),
  };
  vi.mocked(harness.savePreferences).mockResolvedValue(AsyncResult.success({}));
  // Each entry is one row of the menu and the callback that row owns.
  const cases = [
    { label: "Start screen mirror", fired: () => harness.navigation.navigate },
    { label: "Open Terminal", fired: () => harness.launchTerminal },
    { label: "Send files…", fired: () => harness.navigation.navigate },
    { label: "Add to Favorites", fired: () => harness.toggleFavorite },
    { label: "Forget", fired: () => vi.mocked(confirm) },
  ] as const;
  for (const entry of cases) {
    harness.navigation.navigate.mockClear();
    harness.launchTerminal.mockClear();
    harness.toggleFavorite.mockClear();
    vi.mocked(confirm).mockClear();
    using section = await setup({ layout: "list" });
    await act(async () => section.labelled("Start screen mirror · Mac Studio long press")?.click());
    expect(harness.sheet?.title).toBe("Mac Studio");
    expect(menuOpen(section.container)).toBe(true);
    await act(async () => section.labelled(entry.label)?.click());
    expect(entry.fired()).toHaveBeenCalledOnce();
    expect(menuOpen(section.container)).toBe(false);
  }
  harness.nativeModule = null;
});
