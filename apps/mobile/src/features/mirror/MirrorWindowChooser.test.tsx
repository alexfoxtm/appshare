/**
 * The stage window chooser, driven through MirrorStage with the shape the Mac
 * really publishes (`offered: false` plus an offer): the flat list narrows by
 * app and search, duplicates are numbered, a pick sends the live id, and the
 * keyboard a search opens cannot unmount the chooser.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import type {
  InstalledApp,
  InstalledAppOpenResult,
  WindowArtwork,
  WindowChoice,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { WINDOW_LIST_TIMEOUT_MS } from "./mirrorOffers";
import { MirrorStage } from "./MirrorStage";

// The native menu is a view the platform draws; its JS module is not a web
// dependency, so tests stand in a passthrough that keeps its trigger.
vi.mock("../../components/ui/Menu", () => ({
  Menu: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));

const harness = vi.hoisted(() => ({
  width: 390,
  height: 844,
  fontScale: 1,
  platform: "ios" as "ios" | "android",
  keyboardHeight: 0,
  picked: [] as string[],
  cancelled: 0,
  fullScreen: 0,
  /** What native already holds for the live list when the chooser mounts. */
  heldArtwork: [] as WindowArtwork[],
  artworkListeners: new Set<(icon: WindowArtwork) => void>(),
  /** One stable native module per test, so a test can hide one method. */
  nativeModule: {} as {
    getWindowArtwork?: () => Promise<WindowArtwork[]>;
    addListener?: (name: string, listener: (icon: WindowArtwork) => void) => { remove: () => void };
    requestWindowStill?: (opts: { offerId: string; choiceId: string }) => Promise<void>;
    requestInstalledApps?: (opts: { offerId: string }) => Promise<InstalledApp[]>;
    openInstalledApp?: (opts: {
      offerId: string;
      choiceId: string;
    }) => Promise<InstalledAppOpenResult>;
  },
  /** Every still ask the chooser made, in order. */
  stillAsks: [] as { offerId: string; choiceId: string }[],
  /** Every installed-catalog and open ask, in order. */
  installedAsks: [] as { offerId: string }[],
  openAsks: [] as { offerId: string; choiceId: string }[],
  /** Every Image render, so a test can count which slots drew again. */
  imageRenders: [] as { uri: string; contentFit?: string }[],
  /** The arguments the stage passed to the session hook on its latest render. */
  sessionArgs: [] as unknown[],
}));

const choice = (id: string, app: string, title: string, detail?: string): WindowChoice => ({
  id,
  app,
  title,
  ...(detail === undefined ? {} : { detail }),
  kind: "window",
});

const offerA: WindowOffer = {
  offerId: "offer-a",
  phase: "ready",
  catalog: "running",
  choices: [
    choice("w1", "Safari", "Pull request #294"),
    choice("w2", "Safari", "Docs"),
    choice("w3", "Xcode", "MirrorStage.tsx"),
    choice("w4", "Xcode", "MirrorStage.tsx", "Minimized"),
  ],
  page: 0,
  pageCount: 1,
};

const sourcesA = {
  screen: { offered: true, canControl: false, displays: [] },
  // Both native publishers send offered:false beside a ready window.offer.
  window: { offered: false, offer: offerA },
};

function session(overrides: Record<string, unknown> = {}) {
  return {
    acting: false,
    canRequestWindow: true,
    cancelWindow: () => {
      harness.cancelled += 1;
    },
    captureToken: () => ({ macId: "mac-1", owner: "attempt-a" }),
    chooseWindow: async (id: string) => {
      harness.picked.push(id);
    },
    choosing: false,
    shareFullScreen: () => {
      harness.fullScreen += 1;
    },
    connection: {
      phase: "connected",
      macId: "mac-1",
      macName: "Studio",
      owner: "attempt-a",
    },
    control: {
      phase: "idle",
      keyboardVisible: false,
      canToggleKeyboard: false,
      setKeyboard: async () => null,
      inputMode: null,
      keys: null,
      pasteText: null,
    },
    disconnecting: false,
    displaced: false,
    error: null,
    generation: 0,
    getWindowEpoch: () => 0,
    isCurrentShareResult: () => true,
    loading: false,
    openingTo: null,
    pendingOffer: offerA,
    pendingWindow: { macId: "mac-1", owner: "attempt-a" },
    quality: {},
    reload: () => {},
    restartWindow: () => {},
    restarting: false,
    windowRestart: null,
    windowDeadEnd: false,
    selectDisplay: async () => null,
    setMirrorAudio: async () => null,
    setOnlyDisplay: async () => null,
    share: { phase: "starting", target: "window" },
    shareRoute: async () => null,
    shownScreen: null,
    sourcePublication: sourcesA,
    sources: sourcesA,
    switchingTo: null,
    unavailableNotice: null,
    windowEpoch: 0,
    ...overrides,
  };
}

let current = session();

vi.mock("./useMirrorSession", () => ({
  useMirrorSession: (...args: unknown[]) => {
    harness.sessionArgs = args;
    return current;
  },
}));
vi.mock("./useMirrorKeyboard", () => ({
  useMirrorKeyboard: () => ({
    height: harness.keyboardHeight,
    lift: 0,
    reservedHeight: harness.keyboardHeight,
  }),
}));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => null }));
vi.mock("./useMirrorDisconnectName", () => ({
  useMirrorDisconnectName: () => ({ name: "Studio", owner: "attempt-a", isCurrent: () => true }),
}));
vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: async () => {},
  deactivateKeepAwake: async () => {},
}));
vi.mock("./MirrorOverflowMenu", () => ({
  useMirrorMenuActions: () => [],
  MirrorMenu: (props: { children?: ReactNode }) => <>{props.children}</>,
}));
vi.mock("./MirrorDisplayPopover", () => ({ MirrorDisplayPopover: () => null }));
vi.mock("./MirrorChromeSurface", () => ({
  MirrorCornerButtons: () => null,
  MirrorDismissLayer: () => null,
  MirrorHelpPopover: () => null,
  MirrorKeyStrip: () => <div data-key-strip="true" />,
  MirrorTopBar: () => null,
}));

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    isReady: true,
    preferencesLoadState: null,
    retryPreferencesLoad: () => {},
    mirrorGatherOnMatch: false,
    setMirrorGatherOnMatch: () => {},
    mirrorFrameRate: "auto" as const,
    setMirrorFrameRate: () => {},
    mirrorMaxStreamLongEdge: 0,
    setMirrorMaxStreamLongEdge: () => {},
  }),
}));

vi.mock("../../connection/homePairing", () => ({ readLocalNetworkAccess: () => "granted" }));
vi.mock("../../connection/savedMacsNative", () => ({ readDisconnectName: () => null }));

vi.mock("react-native", () => {
  const View = ({ children, className }: { children?: ReactNode; className?: string }) => (
    <div data-class={className}>{children}</div>
  );
  const ScrollView = ({
    children,
    horizontal,
    refreshControl,
  }: {
    children?: ReactNode;
    horizontal?: boolean;
    refreshControl?: ReactNode;
  }) => (
    <div data-scroll={horizontal ? "horizontal" : "vertical"}>
      {refreshControl}
      {children}
    </div>
  );
  const TextInput = ({
    accessibilityLabel,
    placeholder,
    onChangeText,
    onFocus,
    onBlur,
    value,
  }: {
    accessibilityLabel?: string;
    placeholder?: string;
    onChangeText?: (text: string) => void;
    onFocus?: () => void;
    onBlur?: () => void;
    value?: string;
  }) => (
    <input
      aria-label={accessibilityLabel}
      placeholder={placeholder}
      value={value}
      onChange={(event) => onChangeText?.(event.target.value)}
      onFocus={onFocus}
      onBlur={onBlur}
    />
  );
  return {
    View,
    ScrollView,
    TextInput,
    ActivityIndicator: ({ accessibilityLabel }: { accessibilityLabel?: string }) => (
      <span data-spinner="true" aria-label={accessibilityLabel} />
    ),
    RefreshControl: ({
      onRefresh,
      refreshing,
    }: {
      onRefresh?: () => void;
      refreshing?: boolean;
    }) => <button aria-label="Pull to refresh" data-refreshing={refreshing} onClick={onRefresh} />,
    Platform: {
      OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
      isPad: false,
    },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => false,
      isReduceMotionEnabled: async () => true,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: () => {},
      announceForAccessibility: () => {},
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: { addEventListener: () => ({ remove: () => {} }) },
    Linking: { openSettings: async () => {} },
    useWindowDimensions: () => ({
      width: harness.width,
      height: harness.height,
      fontScale: harness.fontScale,
    }),
    Dimensions: {
      get: () => ({ width: harness.width, height: harness.height }),
    },
    Animated: {
      createAnimatedComponent: <T,>(component: T) => component,
      Value: class {
        setValue() {}
        interpolate() {
          return {};
        }
      },
      timing: () => ({ start: (done?: () => void) => done?.() }),
      Easing: { out: () => {}, ease: () => {} },
    },
    Pressable: ({
      children,
      accessibilityLabel,
      accessibilityState,
      disabled,
      onPress,
      className,
      style,
    }: {
      children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean; disabled?: boolean };
      disabled?: boolean;
      onPress?: () => void;
      className?: string;
      style?: unknown;
    }) => (
      <button
        aria-label={accessibilityLabel}
        aria-selected={accessibilityState?.selected}
        data-class={className}
        data-style={style === undefined ? undefined : JSON.stringify(style)}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
      >
        {typeof children === "function" ? children({ pressed: false }) : children}
      </button>
    ),
  };
});

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
vi.mock("react-native-keyboard-controller", () => ({
  KeyboardController: { dismiss: () => {} },
  KeyboardEvents: { addListener: () => ({ remove() {} }) },
  useKeyboardState: (select: (state: { isVisible: boolean; height: number }) => unknown) =>
    select({ isVisible: harness.keyboardHeight > 0, height: harness.keyboardHeight }),
}));
vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children?: ReactNode }) => children,
}));
vi.mock("@react-navigation/native", () => ({
  useNavigation: () => ({ addListener: () => () => {}, setOptions: () => {} }),
}));
// The system bar's items are UIKit bar buttons; here each one draws as a labelled button.
vi.mock("../../components/ui/Toolbar", () => ({
  Toolbar: Object.assign((props: { readonly children?: ReactNode }) => <>{props.children}</>, {
    Button: (props: {
      readonly accessibilityLabel: string;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) => (
      <button
        aria-label={props.accessibilityLabel}
        disabled={props.disabled}
        onClick={props.onPress}
      />
    ),
    Spacer: () => null,
  }),
}));
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));
vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => harness.nativeModule,
}));
vi.mock("expo-image", () => ({
  Image: ({
    source,
    contentFit,
    onDisplay,
    onError,
  }: {
    source: { uri: string };
    contentFit?: string;
    onDisplay: () => void;
    onError?: () => void;
  }) => {
    harness.imageRenders.push({ uri: source.uri, contentFit });
    return <img alt="" src={source.uri} onLoad={onDisplay} onError={onError} />;
  },
}));
vi.mock("expo-constants", () => ({ default: { expoConfig: { version: "0.7.0" } } }));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../native/native-layout-metrics", () => ({ useNativeLayoutMetrics: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-symbol={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
  AppTextInput: ({
    accessibilityLabel,
    placeholder,
    onChangeText,
    onFocus,
    onBlur,
    value,
  }: {
    accessibilityLabel?: string;
    placeholder?: string;
    onChangeText?: (text: string) => void;
    onFocus?: () => void;
    onBlur?: () => void;
    value?: string;
  }) => (
    <input
      aria-label={accessibilityLabel}
      placeholder={placeholder}
      value={value}
      onChange={(event) => onChangeText?.(event.target.value)}
      onFocus={onFocus}
      onBlur={onBlur}
    />
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    onPress,
    disabled,
  }: {
    label?: string;
    onPress?: () => void;
    disabled?: boolean;
  }) => (
    <button aria-label={label} disabled={disabled} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: async () => true }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children?: ReactNode }) => children,
}));
// The themed list rows read their ripple color through uniwind; its runtime
// needs a native appearance this harness does not mock.
vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children }: { children?: ReactNode }) => <section>{children}</section>,
}));

const stageProps = {
  macId: "mac-1",
  revision: "r1",
  active: true,
  foreground: true,
  isRouteActive: () => true,
  subscribeToRouteInactive: () => () => {},
  onClose: () => {},
};

async function renderStage(initialProps: { resuming?: boolean } = {}) {
  let props = initialProps;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<MirrorStage {...stageProps} {...props} />);
  });
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const slot = (label: string) => ({
    icon: button(label)!.querySelector("img")?.getAttribute("src") ?? null,
    placeholder: button(label)!.querySelector('[data-symbol="macwindow"]') !== null,
  });
  /** Every picture in one row's slot, in drawing order. */
  const pictures = (label: string) =>
    [...button(label)!.querySelectorAll("img")].map((image) => image.getAttribute("src"));
  const field = () =>
    container.querySelector<HTMLInputElement>('input[aria-label="Search windows"]');
  return {
    container,
    button,
    slot,
    pictures,
    async arrive(icon: WindowArtwork) {
      await act(async () => {
        for (const listener of harness.artworkListeners) listener(icon);
      });
    },
    /** Native reports every icon on screen as painted. */
    async paint() {
      await act(async () => {
        for (const image of container.querySelectorAll("img")) {
          image.dispatchEvent(new Event("load"));
        }
      });
    },
    /** Native reports one row's icon as undecodable. */
    async failArtwork(label: string) {
      await act(async () => {
        const image = button(label)!.querySelector("img");
        image?.dispatchEvent(new Event("error"));
      });
    },
    /** Native reports one exact picture as undecodable. */
    async failPicture(label: string, uri: string) {
      await act(async () => {
        const image = [...button(label)!.querySelectorAll("img")].find(
          (candidate) => candidate.getAttribute("src") === uri,
        );
        image?.dispatchEvent(new Event("error"));
      });
    },
    field,
    text: () => container.textContent ?? "",
    async press(label: string) {
      await act(async () => button(label)!.click());
    },
    async type(text: string) {
      await act(async () => {
        const input = field()!;
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
        setter.call(input, text);
        input.dispatchEvent(new Event("input", { bubbles: true }));
      });
    },
    async rerender(next: { resuming?: boolean } = props) {
      props = next;
      await act(async () => {
        root.render(<MirrorStage {...stageProps} {...props} />);
      });
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

beforeEach(() => {
  harness.width = 390;
  harness.height = 844;
  harness.fontScale = 1;
  harness.platform = "ios";
  harness.keyboardHeight = 0;
  harness.picked = [];
  harness.cancelled = 0;
  harness.fullScreen = 0;
  harness.heldArtwork = [];
  harness.artworkListeners.clear();
  harness.stillAsks = [];
  harness.installedAsks = [];
  harness.openAsks = [];
  harness.imageRenders = [];
  harness.sessionArgs = [];
  // The same object all along: the facade resolves the native module once.
  harness.nativeModule.getWindowArtwork = async () => harness.heldArtwork;
  harness.nativeModule.addListener = (name, listener) => {
    if (name === "onWindowArtwork") harness.artworkListeners.add(listener);
    return { remove: () => harness.artworkListeners.delete(listener) };
  };
  harness.nativeModule.requestWindowStill = async (opts) => {
    harness.stillAsks.push(opts);
  };
  delete harness.nativeModule.requestInstalledApps;
  delete harness.nativeModule.openInstalledApp;
  current = session();
});

it("lists the Mac’s windows and narrows them by app and search", async () => {
  await using ui = await renderStage();
  expect(ui.text()).toContain("Choose a window");
  expect(ui.text()).toContain("4 windows");
  // A duplicate app + title is numbered, not repeated.
  expect(ui.text()).toContain("MirrorStage.tsx · 2");
  expect(ui.button("Safari, Pull request #294")).not.toBeNull();

  await ui.press("Xcode, 2");
  expect(ui.text()).toContain("2 of 4 windows");
  expect(ui.button("Safari, Pull request #294")).toBeNull();
  expect(ui.button("Xcode, MirrorStage.tsx · 2, Minimized")).not.toBeNull();

  // Tapping the active filter is the way back to All.
  await ui.press("Xcode, 2");
  expect(ui.text()).toContain("4 windows");

  await ui.type("safari");
  expect(ui.text()).toContain("2 of 4 windows");
  expect(ui.button("Xcode, MirrorStage.tsx · 2, Minimized")).toBeNull();

  await ui.type("nothing matches");
  expect(ui.text()).toContain("No windows match “nothing matches”");
  await ui.press("Clear");
  expect(ui.button("Safari, Pull request #294")).not.toBeNull();
});

it("says the share ended over the chooser when its window is gone", async () => {
  current = session({ windowResumeNote: "The window share ended. Choose a window." });
  await using ui = await renderStage();
  expect(ui.text()).toContain("The window share ended. Choose a window.");
  // The chooser still lists the Mac's windows: the line is not a dead end.
  expect(ui.button("Safari, Pull request #294")).not.toBeNull();
});

it("keeps the chooser hidden only while a returning window is being resolved", async () => {
  current = session({ windowResuming: true });
  await using ui = await renderStage();
  expect(ui.text()).not.toContain("Choose a window");

  current = session({ windowResuming: false });
  await ui.rerender();
  expect(ui.text()).toContain("Choose a window");
});

it("forwards the returning press flag to the session hook", async () => {
  await using ui = await renderStage({ resuming: true });
  expect(harness.sessionArgs[11]).toBe(true);

  await ui.rerender({ resuming: false });
  expect(harness.sessionArgs[11]).toBe(false);
});

it("draws every window filter chip at the 44 pt target and keeps the pick marked", async () => {
  await using ui = await renderStage();
  for (const label of ["All, 4", "Safari, 2", "Xcode, 2"]) {
    const chip = ui.button(label)!;
    expect(chip.getAttribute("data-class")).toContain("min-h-[44px]");
    expect(chip.getAttribute("aria-selected")).toBe(label === "All, 4" ? "true" : "false");
  }

  await ui.press("Safari, 2");
  expect(ui.button("Safari, 2")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("All, 4")?.getAttribute("aria-selected")).toBe("false");
  // The narrowed list still names the pick, so the switch shows what it chose.
  expect(ui.text()).toContain("2 of 4 windows");
});

it("names the Mac and says Connected only while it is", async () => {
  await using ui = await renderStage();
  expect(ui.text()).toContain("Studio · Connected · 4 windows");
  current = session({ connection: { phase: "reconnecting", macId: "mac-1", attempt: 1 } });
  await ui.rerender();
  expect(ui.text()).toContain("Reconnecting");
  expect(ui.text()).not.toContain("Connected");
});

it("falls back to the Mac's raw id when no name is known", async () => {
  current = session({
    connection: { phase: "connected", macId: "mac-1", macName: "", owner: "attempt-a" },
  });
  await using ui = await renderStage();
  expect(ui.text()).toContain("mac-1 · Connected · 4 windows");
});

it("sends the live choice id on a pick and keeps Cancel reachable", async () => {
  await using ui = await renderStage();
  await ui.press("Safari, Pull request #294");
  expect(harness.picked).toEqual(["w1"]);
  await ui.press("Cancel");
  expect(harness.cancelled).toBe(1);
});

it("keeps the picked window's icon over the opaque wait while it opens", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "safari.png"));
  await ui.press("Safari, Pull request #294");
  current = session({ choosing: true });
  await ui.rerender();
  // A window switch closes the connection first: no held picture can sit
  // behind this wait, so the cover stays opaque in both states.
  const cover = ui.container.querySelector('[data-class^="absolute inset-0 bg-"]');
  expect(cover).not.toBeNull();
  expect(cover?.getAttribute("data-class")).not.toContain("/50");
  // The icon already on the phone still shows which window is opening.
  expect(ui.container.querySelector('img[src="safari.png"]')).not.toBeNull();
});

it("keeps the chooser mounted when the keyboard leaves the card no room", async () => {
  await using ui = await renderStage();
  expect(ui.field()).not.toBeNull();
  // A landscape-height window with the keyboard up leaves the Display card
  // unreachable; the chooser depends on the pending request, not on it.
  harness.height = 300;
  harness.keyboardHeight = 320;
  await ui.rerender();
  expect(ui.field()).not.toBeNull();
  expect(ui.button("Safari, Pull request #294")).not.toBeNull();
});

it("keeps the Mac key row off the chooser's local search field", async () => {
  harness.keyboardHeight = 336;
  await using ui = await renderStage();
  const keyStrip = () => ui.container.querySelector('[data-key-strip="true"]');
  // The Mac's key row rides the IME while it belongs to the Mac...
  expect(keyStrip()).not.toBeNull();
  // ...but the chooser's search is a local field, so it takes no Mac row.
  await act(async () => ui.field()!.dispatchEvent(new FocusEvent("focusin", { bubbles: true })));
  expect(keyStrip()).toBeNull();
  await act(async () => ui.field()!.dispatchEvent(new FocusEvent("focusout", { bubbles: true })));
  expect(keyStrip()).not.toBeNull();
});

it("drops the search claim when the chooser closes without a blur", async () => {
  harness.keyboardHeight = 336;
  await using ui = await renderStage();
  const keyStrip = () => ui.container.querySelector('[data-key-strip="true"]');
  await act(async () => ui.field()!.dispatchEvent(new FocusEvent("focusin", { bubbles: true })));
  expect(keyStrip()).toBeNull();
  // The chooser unmounts with its field focused, so no focusout reaches the stage.
  current = session({ pendingWindow: null, pendingOffer: undefined });
  await ui.rerender();
  expect(ui.field()).toBeNull();
  expect(keyStrip()).not.toBeNull();
});

it("keeps the search claim while a restart keeps the chooser open", async () => {
  harness.keyboardHeight = 336;
  await using ui = await renderStage();
  const keyStrip = () => ui.container.querySelector('[data-key-strip="true"]');
  await act(async () => ui.field()!.dispatchEvent(new FocusEvent("focusin", { bubbles: true })));
  expect(keyStrip()).toBeNull();
  // The request ended while the chooser stays mounted for its restart: the
  // claim is not dropped until the chooser itself closes.
  current = session({
    pendingWindow: null,
    pendingOffer: undefined,
    restarting: true,
    windowRestart: { phase: "running" },
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  expect(ui.text()).toContain("Looking for open Mac windows…");
  expect(ui.field()).toBeNull();
  expect(keyStrip()).toBeNull();
  // The restart clears, the chooser closes, and the Mac key row returns.
  current = session({ pendingWindow: null, pendingOffer: undefined });
  await ui.rerender();
  expect(keyStrip()).not.toBeNull();
});

it("stacks the row and keeps the filters at 3.12× text", async () => {
  harness.fontScale = 3.12;
  await using ui = await renderStage();
  expect(ui.button("Safari, Pull request #294")?.getAttribute("data-class")).not.toContain(
    "flex-row",
  );
  expect(ui.text()).toContain("All (4)");
  expect(ui.text()).toContain("Xcode (2)");
});

it("keeps the search and the app filter across a Refresh", async () => {
  const restarts = { count: 0 };
  current = session({
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  await using ui = await renderStage();
  await ui.press("Safari, 2");
  await ui.type("Docs");
  expect(ui.text()).toContain("1 of 4 windows");
  await ui.press("Refresh");
  expect(restarts.count).toBe(1);

  // The retry holds no list yet; the chooser stays mounted with its query.
  current = session({
    restarting: true,
    windowRestart: { phase: "running" },
    pendingOffer: undefined,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  // No list, no search field; the query stays inside the mounted chooser.
  expect(ui.field()).toBeNull();
  // Refresh keeps its place (and the reader's focus) but cannot stack a retry.
  expect(ui.button("Refresh")?.hasAttribute("disabled")).toBe(true);

  // The refreshed list comes back: the same filter and search apply to it.
  current = session();
  await ui.rerender();
  expect(ui.field()?.value).toBe("Docs");
  expect(ui.text()).toContain("1 of 4 windows");
  expect(ui.button("Safari, 2")?.getAttribute("aria-selected")).toBe("true");
});

it("refreshes from a pull, one request at a time", async () => {
  const restarts = { count: 0 };
  const restartWindow = () => {
    restarts.count += 1;
  };
  current = session({ restartWindow });
  await using ui = await renderStage();
  expect(ui.button("Pull to refresh")).not.toBeNull();
  await ui.press("Pull to refresh");
  expect(restarts.count).toBe(1);

  // A retry in flight owns the one request: a second pull stacks nothing.
  current = session({
    restarting: true,
    restartWindow,
    windowRestart: { phase: "running" },
    pendingOffer: undefined,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  await ui.press("Pull to refresh");
  expect(restarts.count).toBe(1);
});

it("replaces a failed list with Try again and an empty one with its own actions", async () => {
  const restarts = { count: 0 };
  current = session({
    error: "Couldn’t load the window list.",
    pendingOffer: undefined,
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  await using ui = await renderStage();
  expect(ui.text()).toContain("Couldn’t load the window list.");
  expect(ui.button("Refresh")).toBeNull();
  await ui.press("Try again");
  expect(restarts.count).toBe(1);

  current = session({
    pendingOffer: { ...offerA, choices: [] },
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  await ui.rerender();
  // The empty state speaks for itself and owns its two actions; no third
  // Try again competes with them.
  expect(ui.text()).toContain("No open windows on your Mac");
  expect(ui.button("Try again")).toBeNull();
  // This harness has no catalog path, so only the Full Screen action remains.
  expect(ui.button("Open an App…")).toBeNull();
  await ui.press("Share Full Screen");
  expect(harness.fullScreen).toBe(1);
  expect(harness.cancelled).toBe(0);
  // A pull still refreshes the empty list.
  await ui.press("Pull to refresh");
  expect(restarts.count).toBe(2);
});

it("offers Try again and pull to refresh when the Mac denies the window list", async () => {
  const restarts = { count: 0 };
  current = session({
    pendingOffer: { ...offerA, phase: "denied", choices: [] },
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  await using ui = await renderStage();
  expect(ui.text()).toContain("The Mac did not allow window sharing.");
  expect(ui.button("Refresh")).toBeNull();
  await ui.press("Try again");
  expect(restarts.count).toBe(1);
  await ui.press("Pull to refresh");
  expect(restarts.count).toBe(2);
});

it.each(["ios", "android"] as const)(
  "opens the installed-app catalog from the empty state's primary action on %s",
  async (platform) => {
    harness.platform = platform;
    harness.nativeModule.requestInstalledApps = async (opts) => {
      harness.installedAsks.push(opts);
      return [];
    };
    harness.nativeModule.openInstalledApp = async () => ({ outcome: "couldNotOpen" });
    current = session({ pendingOffer: { ...offerA, choices: [] } });
    await using ui = await renderStage();
    expect(ui.text()).toContain("No open windows on your Mac");
    await ui.press("Open an App…");
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);
  },
);

it.each(["ios", "android"] as const)(
  "asks the app catalog once per press even when the section remounts on %s",
  async (platform) => {
    harness.platform = platform;
    harness.nativeModule.requestInstalledApps = async (opts) => {
      harness.installedAsks.push(opts);
      return [];
    };
    harness.nativeModule.openInstalledApp = async () => ({ outcome: "couldNotOpen" });
    current = session({ pendingOffer: { ...offerA, choices: [] } });
    await using ui = await renderStage();
    await ui.press("Open an App…");
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);

    // A refreshed offer remounts the installed section through its key; the
    // spent press must not ask again.
    const nextOffer: WindowOffer = { ...offerA, offerId: "offer-b", choices: [] };
    current = session({
      pendingOffer: nextOffer,
      sources: { ...sourcesA, window: { offered: false, offer: nextOffer } },
      sourcePublication: { ...sourcesA, window: { offered: false, offer: nextOffer } },
    });
    await ui.rerender();
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);
  },
);

it.each(["ios", "android"] as const)(
  "asks the app catalog again on a second press after a failure on %s",
  async (platform) => {
    harness.platform = platform;
    harness.nativeModule.requestInstalledApps = async (opts) => {
      harness.installedAsks.push(opts);
      throw new Error("no catalog");
    };
    harness.nativeModule.openInstalledApp = async () => ({ outcome: "couldNotOpen" });
    current = session({ pendingOffer: { ...offerA, choices: [] } });
    await using ui = await renderStage();
    await ui.press("Open an App…");
    await ui.press("Open an App…");
    expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }, { offerId: "offer-a" }]);
  },
);

it.each(["ios", "android"] as const)(
  "bounds the wait on %s, then offers Retry and Share Full Screen",
  async (platform) => {
    harness.platform = platform;
    vi.useFakeTimers();
    try {
      let restarts = 0;
      current = session({
        pendingOffer: undefined,
        restartWindow: () => {
          restarts += 1;
        },
        sources: {
          screen: { offered: true, canControl: false, displays: [] },
          window: { offered: false },
        },
      });
      await using ui = await renderStage();
      expect(ui.text()).toContain("Looking for open Mac windows…");
      expect(ui.button("Retry")).toBeNull();
      expect(ui.button("Share Full Screen")).toBeNull();

      await act(async () => {
        vi.advanceTimersByTime(WINDOW_LIST_TIMEOUT_MS);
      });
      expect(ui.text()).toContain("The Mac is taking longer than usual to answer.");
      await ui.press("Share Full Screen");
      expect(harness.fullScreen).toBe(1);
      expect(harness.cancelled).toBe(0);

      // Retry re-arms the bounded wait instead of stacking a second block.
      await act(async () => {
        vi.advanceTimersByTime(WINDOW_LIST_TIMEOUT_MS);
      });
      await ui.press("Retry");
      expect(restarts).toBe(1);
      expect(ui.button("Retry")).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  },
);

it("offers Try again after the shared window closed", async () => {
  const restarts = { count: 0 };
  current = session({
    pendingWindow: null,
    pendingOffer: undefined,
    share: { phase: "ended", reason: "windowClosed" },
    connection: { phase: "closed", macId: "mac-1", reason: "windowClosed" },
    windowDeadEnd: true,
    restartWindow: () => {
      restarts.count += 1;
    },
    reload: () => {
      throw new Error("a closed window is reopened, not just reconnected");
    },
    sources: {
      screen: { offered: false, canControl: false, displays: [] },
      window: { offered: false },
    },
    sourcePublication: {
      screen: { offered: false, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await using ui = await renderStage();
  expect(ui.text()).toContain("The shared window closed.");
  await ui.press("Try again");
  expect(restarts.count).toBe(1);
});

const icon = (choiceId: string, uri: string, offerId = "offer-a"): WindowArtwork => ({
  offerId,
  choiceId,
  kind: "icon",
  uri,
});

const still = (choiceId: string, uri: string, offerId = "offer-a"): WindowArtwork => ({
  offerId,
  choiceId,
  kind: "still",
  uri,
});

it("draws an app’s icon on each of its rows once it paints, and only there", async () => {
  await using ui = await renderStage();
  const labels = [...ui.container.querySelectorAll("button")].map((row) => row.ariaLabel);
  expect(ui.slot("Safari, Docs")).toEqual({ icon: null, placeholder: true });

  // The Mac names the first Safari window; the second one shares its icon.
  await ui.arrive(icon("w1", "safari.png"));
  expect(ui.slot("Safari, Pull request #294").icon).toBe("safari.png");
  // Still decoding: the placeholder holds the slot, so it never goes blank.
  expect(ui.slot("Safari, Docs")).toEqual({ icon: "safari.png", placeholder: true });

  await ui.paint();
  expect(ui.slot("Safari, Docs")).toEqual({ icon: "safari.png", placeholder: false });
  expect(ui.slot("Xcode, MirrorStage.tsx")).toEqual({ icon: null, placeholder: true });
  expect([...ui.container.querySelectorAll("button")].map((row) => row.ariaLabel)).toEqual(labels);

  // A row that search removes and brings back does not blink to the placeholder.
  await ui.type("xcode");
  await ui.type("");
  expect(ui.slot("Safari, Docs")).toEqual({ icon: "safari.png", placeholder: false });
});

it("keeps the symbol when an app’s icon fails to decode", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "broken.png"));
  expect(ui.slot("Safari, Pull request #294")).toEqual({ icon: "broken.png", placeholder: true });
  // A failed decode never paints: the row keeps its symbol instead of a
  // blank slot.
  await ui.failArtwork("Safari, Pull request #294");
  expect(ui.slot("Safari, Pull request #294")).toEqual({ icon: "broken.png", placeholder: true });
});

it("shows icons native held before the chooser mounted", async () => {
  harness.heldArtwork = [icon("w3", "xcode.png")];
  await using ui = await renderStage();
  expect(ui.slot("Xcode, MirrorStage.tsx").icon).toBe("xcode.png");
});

it("ignores an icon for another list and drops icons with their list", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "stale.png", "offer-old"));
  expect(ui.slot("Safari, Docs")).toEqual({ icon: null, placeholder: true });

  await ui.arrive(icon("w1", "safari.png"));
  const offerB = { ...offerA, offerId: "offer-b" };
  current = session({
    pendingOffer: offerB,
    sources: { ...sourcesA, window: { offered: false, offer: offerB } },
  });
  await ui.rerender();
  expect(ui.slot("Safari, Docs")).toEqual({ icon: null, placeholder: true });
  await ui.arrive(icon("w1", "late.png"));
  expect(ui.slot("Safari, Docs").icon).toBeNull();
  await ui.arrive(icon("w1", "fresh.png", "offer-b"));
  expect(ui.slot("Safari, Docs").icon).toBe("fresh.png");
});

it("drops the icons on a pick and stops listening when the chooser goes", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "safari.png"));
  expect(ui.slot("Safari, Docs").icon).toBe("safari.png");
  current = session({ choosing: true });
  await ui.rerender();
  expect(harness.artworkListeners.size).toBe(0);
  current = session();
  await ui.rerender();
  expect(ui.slot("Safari, Docs")).toEqual({ icon: null, placeholder: true });

  // Stop, a lost link and leaving all retire the pending window.
  current = session({ pendingWindow: null, pendingOffer: undefined });
  await ui.rerender();
  expect(harness.artworkListeners.size).toBe(0);
});

it("asks each drawn row once for its still, and again only for a new offer", async () => {
  await using ui = await renderStage();
  expect(harness.stillAsks).toEqual([
    { offerId: "offer-a", choiceId: "w1" },
    { offerId: "offer-a", choiceId: "w2" },
    { offerId: "offer-a", choiceId: "w3" },
    { offerId: "offer-a", choiceId: "w4" },
  ]);
  // A redraw of the same list asks nothing again: one ask per mounted row.
  await ui.rerender();
  expect(harness.stillAsks.length).toBe(4);

  const offerB = { ...offerA, offerId: "offer-b" };
  current = session({
    pendingOffer: offerB,
    sources: { ...sourcesA, window: { offered: false, offer: offerB } },
  });
  await ui.rerender();
  expect(harness.stillAsks.slice(4)).toEqual([
    { offerId: "offer-b", choiceId: "w1" },
    { offerId: "offer-b", choiceId: "w2" },
    { offerId: "offer-b", choiceId: "w3" },
    { offerId: "offer-b", choiceId: "w4" },
  ]);
});

it("draws a still aspect-fit in its own row and keeps the icon under it", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "safari.png"));
  await ui.arrive(still("w1", "still-w1"));
  await ui.arrive(still("w3", "still-w3"));
  // The icon is shared by app name; a still never is.
  expect(ui.pictures("Safari, Pull request #294")).toEqual(["safari.png", "still-w1"]);
  expect(ui.pictures("Safari, Docs")).toEqual(["safari.png"]);
  expect(ui.pictures("Xcode, MirrorStage.tsx")).toEqual(["still-w3"]);
  expect(ui.pictures("Xcode, MirrorStage.tsx · 2, Minimized")).toEqual([]);

  await ui.paint();
  expect(ui.slot("Safari, Pull request #294").placeholder).toBe(false);
  expect(ui.slot("Xcode, MirrorStage.tsx").placeholder).toBe(false);
  expect(ui.slot("Xcode, MirrorStage.tsx · 2, Minimized").placeholder).toBe(true);
  // The still is drawn aspect-fit; the icon keeps filling the slot.
  expect(
    harness.imageRenders
      .filter((render) => render.uri === "still-w1")
      .every((render) => render.contentFit === "contain"),
  ).toBe(true);
  expect(
    harness.imageRenders
      .filter((render) => render.uri === "safari.png")
      .every((render) => render.contentFit === undefined),
  ).toBe(true);
});

it("redraws only the slot that received its still", async () => {
  await using ui = await renderStage();
  harness.imageRenders = [];
  await ui.arrive(still("w3", "still-w3"));
  expect(harness.imageRenders).toEqual([{ uri: "still-w3", contentFit: "contain" }]);
});

it("keeps the symbol when a still fails to decode, and the icon stays", async () => {
  await using ui = await renderStage();
  await ui.arrive(icon("w1", "safari.png"));
  await ui.arrive(still("w1", "broken-still"));
  await ui.failPicture("Safari, Pull request #294", "broken-still");
  expect(ui.pictures("Safari, Pull request #294")).toEqual(["safari.png"]);
  await ui.paint();
  expect(ui.slot("Safari, Pull request #294").placeholder).toBe(false);
});

it("clears stills on a pick and for a new offer", async () => {
  await using ui = await renderStage();
  await ui.arrive(still("w1", "still-w1"));
  expect(ui.pictures("Safari, Pull request #294")).toEqual(["still-w1"]);

  current = session({ choosing: true });
  await ui.rerender();
  expect(harness.artworkListeners.size).toBe(0);
  current = session();
  await ui.rerender();
  expect(ui.pictures("Safari, Pull request #294")).toEqual([]);

  // A new offer starts empty and ignores the old list's late still.
  await ui.arrive(still("w1", "still-w1"));
  const offerB = { ...offerA, offerId: "offer-b" };
  current = session({
    pendingOffer: offerB,
    sources: { ...sourcesA, window: { offered: false, offer: offerB } },
  });
  await ui.rerender();
  expect(ui.pictures("Safari, Pull request #294")).toEqual([]);
  await ui.arrive(still("w1", "late.png"));
  expect(ui.pictures("Safari, Pull request #294")).toEqual([]);
  await ui.arrive(still("w1", "fresh.png", "offer-b"));
  expect(ui.pictures("Safari, Pull request #294")).toEqual(["fresh.png"]);
});

it("asks nothing when the native build has no requestWindowStill", async () => {
  delete harness.nativeModule.requestWindowStill;
  await using ui = await renderStage();
  expect(harness.stillAsks).toEqual([]);
  expect(ui.button("Safari, Pull request #294")).not.toBeNull();
});

it("asks for installed apps from the header and opens one by opaque id only", async () => {
  const installed: InstalledApp[] = [
    { id: "c1", app: "Safari", icon: "safari-app.png" },
    { id: "c2", app: "Notes" },
  ];
  let releaseOpen: (() => void) | undefined;
  harness.nativeModule.requestInstalledApps = async (opts) => {
    harness.installedAsks.push(opts);
    return installed;
  };
  harness.nativeModule.openInstalledApp = async (opts) => {
    harness.openAsks.push(opts);
    await new Promise<void>((resolve) => {
      releaseOpen = resolve;
    });
    return { outcome: "alreadyOpen" };
  };
  await using ui = await renderStage();
  // Nothing is asked for until the header is pressed.
  expect(harness.installedAsks).toEqual([]);
  expect(ui.button("Safari, no open window. Opens on your Mac.")).toBeNull();
  await ui.press("Open an app");
  expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);
  expect(ui.button("Safari, no open window. Opens on your Mac.")).not.toBeNull();
  expect(harness.imageRenders).toContainEqual({ uri: "safari-app.png", contentFit: "contain" });
  // The row is not a window: the count line does not move.
  expect(ui.text()).toContain("4 windows");

  await ui.press("Safari, no open window. Opens on your Mac.");
  // Only the Mac's opaque ids cross: no bundle id, path, pid or window number.
  expect(harness.openAsks).toEqual([{ offerId: "offer-a", choiceId: "c1" }]);
  await ui.press("Notes, no open window. Opens on your Mac.");
  expect(harness.openAsks).toEqual([{ offerId: "offer-a", choiceId: "c1" }]);
  await act(async () => {
    releaseOpen?.();
  });
  expect(ui.text()).toContain("Already open on your Mac.");

  // A chip is a window filter: the installed section hides.
  await ui.press("Safari, 2");
  expect(ui.button("Open an app")).toBeNull();
});

it("refreshes the list once per open, and never for a refusal", async () => {
  const restarts = { count: 0 };
  const outcomes: InstalledAppOpenResult[] = [];
  current = session({
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async (opts) => {
    harness.openAsks.push(opts);
    return outcomes.shift() ?? { outcome: "couldNotOpen" };
  };
  await using ui = await renderStage();
  await ui.press("Open an app");

  // The opened app's window is not in the frozen list: one refresh asks again.
  outcomes.push({ outcome: "opened" });
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(1);
  expect(ui.text()).toContain("Opened on your Mac.");

  // Already open still means the window may be missing from the list.
  outcomes.push({ outcome: "alreadyOpen" });
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(2);

  // A refusal changes nothing on the Mac, so nothing refreshes.
  outcomes.push({ outcome: "couldNotOpen" });
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(2);
  expect(ui.text()).toContain("Couldn’t open Safari.");
});

it("keeps the Opened note through the restart’s pending state", async () => {
  const restarts = { count: 0 };
  current = session({
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async () => ({ outcome: "opened" });
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(1);

  // The retry clears the offer and remounts the installed section: the note
  // lives in the chooser now, beside the pending wait, never an empty list.
  current = session({
    restarting: true,
    windowRestart: { phase: "running" },
    pendingOffer: undefined,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  expect(ui.text()).toContain("Opened on your Mac.");
  expect(ui.text()).toContain("Looking for open Mac windows…");
  expect(ui.text()).not.toContain("No open windows on your Mac");
});

it("ignores an open answer that lands after a window was picked", async () => {
  const restarts = { count: 0 };
  let releaseOpen: (() => void) | undefined;
  current = session({
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async () => {
    await new Promise<void>((resolve) => {
      releaseOpen = resolve;
    });
    return { outcome: "opened" };
  };
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");

  // The person picks a window while the open is still in flight.
  await ui.press("Safari, Pull request #294");
  expect(harness.picked).toEqual(["w1"]);
  await act(async () => {
    releaseOpen?.();
  });
  // The picked share owns the chooser: the late answer restarts nothing.
  expect(restarts.count).toBe(0);
});

it("still ignores a late answer once the pick was accepted", async () => {
  const restarts = { count: 0 };
  let releaseOpen: (() => void) | undefined;
  const restartWindow = () => {
    restarts.count += 1;
  };
  current = session({ restartWindow });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async () => {
    await new Promise<void>((resolve) => {
      releaseOpen = resolve;
    });
    return { outcome: "opened" };
  };
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  await ui.press("Safari, Pull request #294");

  // The pick is accepted: choosing goes true, then false, and the chooser
  // stays mounted on the pending window.
  current = session({ choosing: true, restartWindow });
  await ui.rerender();
  current = session({
    choosing: false,
    pendingOffer: undefined,
    restartWindow,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  await act(async () => {
    releaseOpen?.();
  });
  expect(restarts.count).toBe(0);
});

it("refreshes again after a restart tore the pick down", async () => {
  const restarts = { count: 0 };
  const restartWindow = () => {
    restarts.count += 1;
  };
  current = session({ restartWindow });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async () => ({ outcome: "opened" });
  await using ui = await renderStage();

  // A pick owns the chooser...
  await ui.press("Safari, Pull request #294");
  current = session({ choosing: true, restartWindow });
  await ui.rerender();
  // ...until Refresh tears it down: the list goes pending, then comes back.
  current = session({
    choosing: false,
    restarting: true,
    windowRestart: { phase: "running" },
    pendingOffer: undefined,
    restartWindow,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  current = session({ restartWindow });
  await ui.rerender();

  // The next open refreshes the chooser again.
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(1);
});

it("refreshes again after a refused pick returns to the list", async () => {
  const restarts = { count: 0 };
  const restartWindow = () => {
    restarts.count += 1;
  };
  current = session({ restartWindow });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  harness.nativeModule.openInstalledApp = async () => ({ outcome: "opened" });
  await using ui = await renderStage();

  // A pick owns the chooser...
  await ui.press("Safari, Pull request #294");
  expect(harness.picked).toEqual(["w1"]);
  current = session({ choosing: true, restartWindow });
  await ui.rerender();
  // ...until the pick is refused: choosing drops while the ready list stays.
  current = session({ choosing: false, restartWindow });
  await ui.rerender();

  // The refused pick is abandoned, so the next open refreshes the list once.
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(1);
});

it("does not refresh when the open ask rejects, and lets the row try again", async () => {
  const restarts = { count: 0 };
  const restartWindow = () => {
    restarts.count += 1;
  };
  current = session({ restartWindow });
  harness.nativeModule.requestInstalledApps = async () => [{ id: "c1", app: "Safari" }];
  let attempts = 0;
  harness.nativeModule.openInstalledApp = async (opts) => {
    harness.openAsks.push(opts);
    attempts += 1;
    if (attempts === 1) throw new Error("no answer");
    return { outcome: "opened" };
  };
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(0);
  expect(ui.text()).toContain("Couldn’t open Safari.");
  expect(ui.button("Safari, no open window. Opens on your Mac.")?.hasAttribute("disabled")).toBe(
    false,
  );

  // The rejected ask releases the row: a later successful open refreshes once.
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(harness.openAsks).toHaveLength(2);
  expect(restarts.count).toBe(1);
  expect(ui.text()).toContain("Opened on your Mac.");
});

it("keeps the Opened note when the refreshed list comes back empty", async () => {
  const restarts = { count: 0 };
  const restartWindow = () => {
    restarts.count += 1;
  };
  const outcomes: InstalledAppOpenResult[] = [
    { outcome: "opened" },
    { outcome: "alreadyOpen", note: "  Opened Safari in front.  " },
  ];
  current = session({ restartWindow });
  harness.nativeModule.requestInstalledApps = async (opts) => {
    harness.installedAsks.push(opts);
    return [{ id: "c1", app: "Safari" }];
  };
  harness.nativeModule.openInstalledApp = async (opts) => {
    harness.openAsks.push(opts);
    return outcomes.shift()!;
  };
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(1);

  // The retry drops the old offer and then returns an empty window list.
  current = session({
    restarting: true,
    windowRestart: { phase: "running" },
    pendingOffer: undefined,
    restartWindow,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    },
  });
  await ui.rerender();
  const emptyOffer: WindowOffer = { ...offerA, offerId: "offer-b", choices: [] };
  current = session({
    pendingOffer: emptyOffer,
    restartWindow,
    sources: {
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false, offer: emptyOffer },
    },
  });
  await ui.rerender();
  expect(ui.text()).toContain("Opened on your Mac.");
  expect(ui.text()).toContain("No open windows on your Mac");
  expect(ui.button("Try again")).toBeNull();
  expect(ui.button("Open an app")).toBeNull();

  // The refreshed offer's installed section still opens an app, and its
  // custom note replaces the old one with one more refresh.
  await ui.press("Open an App…");
  expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }, { offerId: "offer-b" }]);
  await ui.press("Safari, no open window. Opens on your Mac.");
  expect(restarts.count).toBe(2);
  expect(ui.text()).toContain("Opened Safari in front.");
  expect(ui.text()).not.toContain("Opened on your Mac.");
});

it("keeps one open and one refresh when a second app is tapped in flight", async () => {
  const restarts = { count: 0 };
  let releaseOpen: ((result: InstalledAppOpenResult) => void) | undefined;
  current = session({
    restartWindow: () => {
      restarts.count += 1;
    },
  });
  harness.nativeModule.requestInstalledApps = async () => [
    { id: "c1", app: "Safari" },
    { id: "c2", app: "Notes" },
  ];
  harness.nativeModule.openInstalledApp = async (opts) => {
    harness.openAsks.push(opts);
    return await new Promise<InstalledAppOpenResult>((resolve) => {
      releaseOpen = resolve;
    });
  };
  await using ui = await renderStage();
  await ui.press("Open an app");
  await ui.press("Safari, no open window. Opens on your Mac.");
  await ui.press("Notes, no open window. Opens on your Mac.");
  expect(harness.openAsks).toEqual([{ offerId: "offer-a", choiceId: "c1" }]);
  expect(restarts.count).toBe(0);

  await act(async () => {
    releaseOpen?.({ outcome: "opened" });
  });
  expect(restarts.count).toBe(1);
  expect(ui.text()).toContain("Opened on your Mac.");
});

it("keeps the Open an app header when the catalog comes back empty", async () => {
  harness.nativeModule.requestInstalledApps = async (opts) => {
    harness.installedAsks.push(opts);
    return [];
  };
  harness.nativeModule.openInstalledApp = async () => ({ outcome: "couldNotOpen" });
  await using ui = await renderStage();
  await ui.press("Open an app");
  expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }]);
  // An empty answer draws no rows but leaves the section mounted: the header
  // is the only way back, so it stays pressable and asks again.
  expect(ui.button("Open an app")).not.toBeNull();
  expect(ui.button("Open an app")?.hasAttribute("disabled")).toBe(false);
  await ui.press("Open an app");
  expect(harness.installedAsks).toEqual([{ offerId: "offer-a" }, { offerId: "offer-a" }]);
});
