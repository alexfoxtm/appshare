/**
 * The stage window chooser, driven through MirrorStage with the shape the Mac
 * really publishes (`offered: false` plus an offer): the flat list narrows by
 * app and search, duplicates are numbered, a pick sends the live id, and the
 * keyboard a search opens cannot unmount the chooser.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import type { WindowChoice, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorStage } from "./MirrorStage";

const harness = vi.hoisted(() => ({
  width: 390,
  height: 844,
  fontScale: 1,
  keyboardHeight: 0,
  picked: [] as string[],
  cancelled: 0,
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
  siblings: [],
};

function session(overrides: Record<string, unknown> = {}) {
  return {
    acting: false,
    canRequestMirrorControl: false,
    canRequestWindow: true,
    cancelWindow: () => {
      harness.cancelled += 1;
    },
    captureToken: () => ({ macId: "mac-1", owner: "attempt-a" }),
    chooseWindow: async (id: string) => {
      harness.picked.push(id);
    },
    choosing: false,
    connection: {
      phase: "connected",
      macId: "mac-1",
      macName: "Studio",
      owner: "attempt-a",
      route: "network",
    },
    control: {
      phase: "idle",
      keyboardVisible: false,
      canToggleKeyboard: false,
      setKeyboard: async () => null,
      inputMode: null,
      keys: null,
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
    requestMirrorControl: async () => null,
    requestWindowChoices: async () => offerA,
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
  useMirrorSession: () => current,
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
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));
vi.mock("./MirrorOverflowMenu", () => ({ MirrorOverflowMenu: () => null }));
vi.mock("./MirrorDisplayPopover", () => ({ MirrorDisplayPopover: () => null }));
vi.mock("./MirrorChromeSurface", () => ({
  floatingDuoWidth: () => 0,
  MirrorCornerButtons: () => null,
  MirrorDismissLayer: () => null,
  MirrorDuoRail: () => null,
  MirrorHelpPopover: () => null,
  MirrorKeyStrip: () => null,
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
  const View = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  const ScrollView = ({ children, horizontal }: { children?: ReactNode; horizontal?: boolean }) => (
    <div data-scroll={horizontal ? "horizontal" : "vertical"}>{children}</div>
  );
  const TextInput = ({
    accessibilityLabel,
    placeholder,
    onChangeText,
    value,
  }: {
    accessibilityLabel?: string;
    placeholder?: string;
    onChangeText?: (text: string) => void;
    value?: string;
  }) => (
    <input
      aria-label={accessibilityLabel}
      placeholder={placeholder}
      value={value}
      onChange={(event) => onChangeText?.(event.target.value)}
    />
  );
  return {
    View,
    ScrollView,
    TextInput,
    ActivityIndicator: ({ accessibilityLabel }: { accessibilityLabel?: string }) => (
      <span data-spinner="true" aria-label={accessibilityLabel} />
    ),
    Platform: { OS: "ios", isPad: false },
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
vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));
vi.mock("expo-constants", () => ({ default: { expoConfig: { version: "0.7.0" } } }));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../native/native-layout-metrics", () => ({ useNativeLayoutMetrics: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
  AppTextInput: ({
    accessibilityLabel,
    placeholder,
    onChangeText,
    value,
  }: {
    accessibilityLabel?: string;
    placeholder?: string;
    onChangeText?: (text: string) => void;
    value?: string;
  }) => (
    <input
      aria-label={accessibilityLabel}
      placeholder={placeholder}
      value={value}
      onChange={(event) => onChangeText?.(event.target.value)}
    />
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label?: string; onPress?: () => void }) => (
    <button aria-label={label} onClick={onPress}>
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

async function renderStage() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<MirrorStage {...stageProps} />);
  });
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const field = () =>
    container.querySelector<HTMLInputElement>('input[aria-label="Search windows"]');
  return {
    container,
    button,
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
    async rerender() {
      await act(async () => {
        root.render(<MirrorStage {...stageProps} />);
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
  harness.keyboardHeight = 0;
  harness.picked = [];
  harness.cancelled = 0;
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

it("sends the live choice id on a pick and keeps Cancel reachable", async () => {
  await using ui = await renderStage();
  await ui.press("Safari, Pull request #294");
  expect(harness.picked).toEqual(["w1"]);
  await ui.press("Cancel");
  expect(harness.cancelled).toBe(1);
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
      siblings: [],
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

it("replaces a failed or empty list with Try again", async () => {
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
  expect(ui.button("Try again")).not.toBeNull();
  await ui.press("Try again");
  expect(restarts.count).toBe(2);
});

it("offers Try again after the shared window closed", async () => {
  const restarts = { count: 0 };
  current = session({
    pendingWindow: null,
    pendingOffer: undefined,
    share: { phase: "ended", reason: "windowClosed" },
    connection: { phase: "closed", macId: "mac-1", reason: "windowClosed", willRetry: false },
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
      siblings: [],
    },
    sourcePublication: {
      screen: { offered: false, canControl: false, displays: [] },
      window: { offered: false },
      siblings: [],
    },
  });
  await using ui = await renderStage();
  expect(ui.text()).toContain("The shared window closed.");
  await ui.press("Try again");
  expect(restarts.count).toBe(1);
});
