/**
 * Display stays closable while a window request blocks new openings, and a
 * stalled window start offers Try again - never a screen start.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import { MirrorStage, MIRROR_POINTER_GUARD_MS } from "./MirrorStage";

const harness = vi.hoisted(() => ({
  width: 390,
  height: 844,
  fontScale: 1,
  keyboardHeight: 0,
  restarts: 0,
  retries: 0,
  chooseAnother: 0,
  announce: vi.fn(),
  /** Whether this case mounts the native picture (the guard tests need one). */
  mountPicture: false,
  send: {
    begins: [] as unknown[],
    dispatch: vi.fn(),
    dialog: null as null | { onCancel?: () => void; onConfirm?: () => void },
  },
  metrics: null as null | {
    width: number;
    height: number;
    hasHinge: boolean;
    horizontalSizeClass: "compact" | "regular";
    verticalBarEdge: "none" | "left" | "right";
    safeArea: { top: number; bottom: number; left: number; right: number };
    reservedRegions: never[];
  },
  posture: null as null | {
    orientation: "horizontal" | "vertical";
    bent: boolean | null;
    rect: { x: number; y: number; width: number; height: number };
  },
}));

const sources = {
  screen: {
    offered: true,
    canControl: false,
    displays: [{ id: "a", name: "Studio" }],
  },
  window: { offered: false },
};

function session(overrides: Record<string, unknown> = {}) {
  return {
    acting: false,
    canRequestWindow: true,
    cancelWindow: () => {},
    captureToken: () => ({ macId: "mac-1", owner: "attempt-a" }),
    chooseWindow: async () => {},
    choosing: false,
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
    pendingOffer: undefined,
    pendingWindow: null,
    quality: {},
    reload: () => {},
    restartWindow: () => {
      harness.restarts += 1;
    },
    retryWindow: () => {
      harness.retries += 1;
    },
    chooseAnotherWindow: () => {
      harness.chooseAnother += 1;
    },
    windowWait: null,
    restarting: false,
    windowRestart: null,
    windowDeadEnd: false,
    selectDisplay: async () => null,
    setMirrorAudio: async () => null,
    setOnlyDisplay: async () => null,
    share: { phase: "none" },
    shareRoute: async () => null,
    shownScreen: null,
    sourcePublication: sources,
    sources,
    stopAndDisconnect: vi.fn(async () => null),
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
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => harness.posture }));
vi.mock("./useMirrorDisconnectName", () => ({
  useMirrorDisconnectName: () => ({ name: "Studio", owner: "attempt-a", isCurrent: () => true }),
}));
vi.mock("./MirrorOverflowMenu", () => ({
  useMirrorMenuActions: (props: {
    hideControls?: { onPress: () => void } | null;
    sendFiles?: { onPress: () => void } | null;
  }) => [
    ...(props.sendFiles
      ? [{ key: "send-files", label: "Send File to Mac…", onPress: props.sendFiles.onPress }]
      : []),
    ...(props.hideControls
      ? [{ key: "hide-controls", label: "Hide controls", onPress: props.hideControls.onPress }]
      : []),
  ],
  MirrorMenu: (props: {
    children?: ReactNode;
    actions?: readonly { key: string; label: string; onPress?: () => void }[];
    onOpenChange?: (open: boolean) => void;
  }) => (
    <>
      {props.children}
      <button aria-label="Open More menu" onClick={() => props.onOpenChange?.(true)} />
      <button aria-label="Close More menu" onClick={() => props.onOpenChange?.(false)} />
      {props.actions?.map((action) => (
        <button key={action.key} aria-label={action.label} onClick={action.onPress}>
          {action.label}
        </button>
      ))}
    </>
  ),
}));
vi.mock("../send-files/sendFilesNative", () => ({ isSendFilesAvailable: () => true }));
vi.mock("../send-files/sendFilesSelection", () => ({
  beginSend: (row: unknown) => {
    harness.send.begins.push(row);
    return { macId: "mac-1", revision: "r1", owner: 7, name: "Studio" };
  },
}));
vi.mock("./MirrorWindowChooser", () => ({ MirrorWindowChooser: () => null }));
// The native Mirror view is the one surface a stray click could reach: a
// guard test mounts it as an inspectable element and reads its pointerEvents.
vi.mock("../../../modules/appshare-mirror/src/index.ts", async (importOriginal) => {
  const actual = await importOriginal<Record<string, unknown>>();
  return {
    ...actual,
    getOptionalAppShareMirrorView: () =>
      harness.mountPicture
        ? (props: { pointerEvents?: string }) => (
            <div data-testid="mirror-view" data-pointer-events={props.pointerEvents} />
          )
        : null,
  };
});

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
  const View = ({
    children,
    pointerEvents,
    testID,
  }: {
    children?: ReactNode;
    pointerEvents?: string;
    testID?: string;
  }) => (
    <div data-pointer-events={pointerEvents} data-testid={testID}>
      {children}
    </div>
  );
  const ScrollView = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  return {
    View,
    ScrollView,
    Platform: { OS: "ios", isPad: false },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => false,
      isReduceMotionEnabled: async () => true,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: () => {},
      announceForAccessibility: (text: string) => harness.announce(text),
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
        stopAnimation() {}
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
    }: {
      children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean; disabled?: boolean; expanded?: boolean };
      disabled?: boolean;
      onPress?: () => void;
      className?: string;
    }) => (
      <button
        aria-label={accessibilityLabel}
        aria-selected={accessibilityState?.selected}
        aria-disabled={accessibilityState?.disabled}
        aria-expanded={accessibilityState?.expanded}
        data-class={className}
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
  useNavigation: () => ({
    addListener: () => () => {},
    setOptions: () => {},
    dispatch: harness.send.dispatch,
  }),
  StackActions: {
    replace: (name: string, params: unknown) => ({ type: "replace", name, params }),
  },
}));
// The system bar's items are UIKit bar buttons; here each one draws as a labelled button.
// The native menu draws its rows only after a press; here every action is a
// button and a press dispatches by id, as MenuView reports it.
vi.mock("../../components/ui/Menu", () => {
  type Row = { id?: string; title: string; subactions?: Row[] };
  const rows = (list: Row[], onPressAction?: (event: { nativeEvent: { event: string } }) => void) =>
    list.map((row) => (
      <div key={row.id ?? row.title}>
        <button
          aria-label={row.title}
          onClick={() => {
            if (row.id !== undefined) onPressAction?.({ nativeEvent: { event: row.id } });
          }}
        >
          {row.title}
        </button>
        {row.subactions === undefined ? null : rows(row.subactions, onPressAction)}
      </div>
    ));
  return {
    Menu: (props: {
      children?: ReactNode;
      actions?: Row[];
      onPressAction?: (event: { nativeEvent: { event: string } }) => void;
    }) => (
      <>
        {props.children}
        {props.actions === undefined ? null : rows(props.actions, props.onPressAction)}
      </>
    ),
  };
});
vi.mock("../../components/ui/Toolbar", () => {
  const MenuAction = (props: {
    readonly children?: ReactNode;
    readonly disabled?: boolean;
    readonly onPress?: () => void;
  }) => (
    <button
      aria-label={typeof props.children === "string" ? props.children : undefined}
      disabled={props.disabled}
      onClick={props.onPress}
    >
      {props.children}
    </button>
  );
  return {
    Toolbar: Object.assign((props: { readonly children?: ReactNode }) => <>{props.children}</>, {
      Button: (props: {
        readonly accessibilityLabel: string;
        readonly disabled?: boolean;
        readonly icon?: unknown;
        readonly onPress?: () => void;
      }) => (
        <button
          aria-label={props.accessibilityLabel}
          data-icon={String(props.icon)}
          disabled={props.disabled}
          onClick={props.onPress}
        />
      ),
      // The native menu draws its rows only after a press; here they stay in
      // the tree so the same action can be pressed again after a cancel.
      Menu: Object.assign(
        (props: { readonly accessibilityLabel?: string; readonly children?: ReactNode }) => (
          <>
            <button aria-label={props.accessibilityLabel} />
            {props.children}
          </>
        ),
        { Action: MenuAction },
      ),
      MenuAction,
      Spacer: () => null,
    }),
  };
});
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));
vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => ({}),
}));
vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: async () => undefined,
  deactivateKeepAwake: async () => undefined,
}));
vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("expo-constants", () => ({ default: { expoConfig: { version: "0.7.0" } } }));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => harness.metrics,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <i data-symbol={name} />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
  AppTextInput: () => null,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label?: string; onPress?: () => void }) => (
    <button aria-label={label} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({
  confirm: (request: { onCancel?: () => void; onConfirm?: () => void }) => {
    harness.send.dialog = request;
  },
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
  }) => <div aria-label={accessibilityLabel}>{children}</div>,
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children?: ReactNode }) => children,
}));
// The themed list rows read their ripple color through uniwind; its runtime
// needs a native appearance this harness does not mock.
vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children, title }: { children?: ReactNode; title?: string }) => (
    <section aria-label={title}>{children}</section>
  ),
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

async function renderStage(overrides: Partial<ComponentProps<typeof MirrorStage>> = {}) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<MirrorStage {...stageProps} {...overrides} />);
  });
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const card = () => container.querySelector<HTMLElement>('[aria-label="Share Source"]');
  const byTestId = (testID: string) =>
    container.querySelector<HTMLElement>(`[data-testid="${testID}"]`);
  return {
    button,
    card,
    byTestId,
    labels: () =>
      [...container.querySelectorAll("button")].map((entry) => entry.getAttribute("aria-label")),
    text: () => container.textContent ?? "",
    async press(label: string) {
      await act(async () => button(label)!.click());
    },
    async advance(ms: number) {
      await act(async () => {
        await vi.advanceTimersByTimeAsync(ms);
      });
    },
    async rerender() {
      await act(async () => {
        root.render(<MirrorStage {...stageProps} {...overrides} />);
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
  harness.restarts = 0;
  harness.retries = 0;
  harness.chooseAnother = 0;
  harness.metrics = null;
  harness.posture = null;
  harness.mountPicture = false;
  harness.announce.mockClear();
  harness.send.begins.length = 0;
  harness.send.dispatch.mockClear();
  harness.send.dialog = null;
  current = session();
});

// The Duo rail exists only in the iOS grammar; the android transform draws the top bar.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

it.skipIf(isAndroid)("gives Share Source one glyph and one name per active mode", async () => {
  harness.width = 951;
  harness.height = 669;
  harness.metrics = {
    width: 951,
    height: 669,
    hasHinge: true,
    horizontalSizeClass: "compact",
    verticalBarEdge: "right",
    safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
    reservedRegions: [],
  };
  const matched = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231";
  const modes = [
    {
      name: "Mac display",
      session: { share: { phase: "sharing", target: "screen", displayId: "a" } },
      icon: "desktopcomputer",
      label: "Open display options",
    },
    {
      name: "matched display",
      session: {
        share: { phase: "sharing", target: "screen", displayId: matched },
        shownScreen: { id: matched, label: "Match this device" },
      },
      icon: "iphone",
      label: "Open display options, Matched Display",
    },
    {
      name: "app window",
      session: {
        share: {
          phase: "sharing",
          target: "window",
          app: "Xcode",
          title: "MirrorStage.tsx",
        },
      },
      icon: "macwindow",
      label: "Open display options, App Window",
    },
  ];
  for (const mode of modes) {
    current = session(mode.session);
    const ui = await renderStage();
    try {
      const control = ui.button(mode.label);
      expect(control, mode.name).not.toBeNull();
      expect(control!.dataset.icon, mode.name).toBe(mode.icon);
    } finally {
      await ui[Symbol.asyncDispose]();
    }
  }
});

it("keeps an open Display card closable while a window request blocks new ones", async () => {
  await using ui = await renderStage();
  expect(ui.card()).toBeNull();
  await ui.press("Open display options");
  expect(ui.card()).not.toBeNull();

  // A window request becomes pending while the card is open: the opening
  // guard now refuses, but this card is already open and must stay closable.
  current = session({
    pendingWindow: { macId: "mac-1", owner: "attempt-a" },
    share: { phase: "starting", target: "window" },
  });
  await ui.rerender();
  expect(ui.card()).not.toBeNull();
  const display = ui.button("Open display options")!;
  expect(display.disabled).toBe(false);
  await ui.press("Open display options");
  expect(ui.card()).toBeNull();

  // Closed and blocked, the same button cannot open anything.
  expect(ui.button("Open display options")!.disabled).toBe(true);
  await ui.press("Open display options");
  expect(ui.card()).toBeNull();
});

it("keeps the picture deaf for 180 ms after the Display card closes", async () => {
  vi.useFakeTimers();
  harness.mountPicture = true;
  try {
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 100, height: 100 },
      },
    });
    await using ui = await renderStage();
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
    await ui.press("Open display options");
    expect(ui.card()).not.toBeNull();
    // The trigger's second press is an overlay open -> closed transition.
    await ui.press("Open display options");
    expect(ui.card()).toBeNull();
    expect(ui.byTestId("mirror-pointer-guard")).not.toBeNull();
    // The native picture itself refuses touches, not just the guard's frame.
    expect(ui.byTestId("mirror-view")?.getAttribute("data-pointer-events")).toBe("none");
    expect(ui.byTestId("mirror-region-trackpad")?.getAttribute("data-pointer-events")).toBe("none");
    // One frame short of the guard: still deaf.
    await ui.advance(MIRROR_POINTER_GUARD_MS - 1);
    expect(ui.byTestId("mirror-pointer-guard")).not.toBeNull();
    await ui.advance(1);
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
    expect(ui.byTestId("mirror-view")?.getAttribute("data-pointer-events")).toBe("auto");
    expect(ui.byTestId("mirror-region-trackpad")?.getAttribute("data-pointer-events")).toBe(
      "box-none",
    );
  } finally {
    vi.useRealTimers();
  }
});

it("keeps the picture deaf after the More menu closes", async () => {
  vi.useFakeTimers();
  harness.mountPicture = true;
  try {
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 100, height: 100 },
      },
    });
    await using ui = await renderStage();
    expect(ui.labels()).toContain("Open More menu");
    await ui.press("Open More menu");
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
    await ui.press("Close More menu");
    expect(ui.byTestId("mirror-pointer-guard")).not.toBeNull();
    expect(ui.byTestId("mirror-view")?.getAttribute("data-pointer-events")).toBe("none");
    await ui.advance(MIRROR_POINTER_GUARD_MS);
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("keeps the picture deaf after the help sheet closes", async () => {
  vi.useFakeTimers();
  harness.mountPicture = true;
  try {
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 100, height: 100 },
      },
    });
    await using ui = await renderStage();
    await ui.press("Gestures and help");
    expect(ui.byTestId("mirror-help")).not.toBeNull();
    await ui.press("Close help");
    expect(ui.byTestId("mirror-help")).toBeNull();
    expect(ui.byTestId("mirror-pointer-guard")).not.toBeNull();
    await ui.advance(MIRROR_POINTER_GUARD_MS);
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("guards the picture when Show controls brings the rail back", async () => {
  vi.useFakeTimers();
  harness.mountPicture = true;
  try {
    harness.width = 951;
    harness.height = 669;
    harness.metrics = {
      width: 951,
      height: 669,
      hasHinge: true,
      horizontalSizeClass: "compact",
      verticalBarEdge: "right",
      safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
      reservedRegions: [],
    };
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 1600, height: 1000 },
      },
    });
    await using ui = await renderStage();
    // The more menu's Hide controls is the default way to a clean picture;
    // the handle is then the way back.
    await ui.press("Hide controls");
    await ui.advance(MIRROR_POINTER_GUARD_MS);
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
    await ui.press("Show controls");
    expect(ui.byTestId("mirror-pointer-guard")).not.toBeNull();
    await ui.advance(MIRROR_POINTER_GUARD_MS);
    expect(ui.byTestId("mirror-pointer-guard")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("keeps the input toggle during a window share, disabled: Direct Touch is the only input", async () => {
  await using ui = await renderStage();
  expect(ui.button("Switch to Trackpad")).not.toBeNull();

  current = session({
    share: {
      phase: "sharing",
      target: "window",
      app: "Finder",
      title: "Desktop",
      picture: { width: 100, height: 100 },
    },
  });
  await ui.rerender();
  // One rail, one control set: a window share cannot interpret Touchpad, so
  // the toggle stays and refuses instead of disappearing.
  const toggle = ui.button("Switch to Trackpad");
  expect(toggle).not.toBeNull();
  expect(toggle!.disabled).toBe(true);
});

it("keeps the Duo rail up for 8 s after it opens, even on a reported hinge", async () => {
  vi.useFakeTimers();
  try {
    harness.width = 951;
    harness.height = 669;
    harness.metrics = {
      width: 951,
      height: 669,
      hasHinge: true,
      horizontalSizeClass: "compact",
      verticalBarEdge: "right",
      safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
      reservedRegions: [],
    };
    // A flat-open Duo still reports its hinge. That must not pin the rail:
    // the picture already keeps off the fold, so the rail can leave.
    harness.posture = {
      orientation: "vertical",
      bent: null,
      rect: { x: 474, y: 0, width: 3, height: 669 },
    };
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 1600, height: 1000 },
      },
      control: {
        phase: "active",
        keyboardVisible: false,
        canToggleKeyboard: false,
        setKeyboard: async () => null,
        inputMode: {
          mode: "touchpad",
          pending: false,
          canSelect: true,
          select: async () => null,
        },
        keys: null,
        pasteText: null,
      },
    });
    await using ui = await renderStage({ autoTuckControls: true });
    // Pointer mode is on and the rail is up.
    expect(ui.button("Switch to Direct Touch")).not.toBeNull();
    expect(ui.button("More options")).not.toBeNull();
    // The rail is a column of targets: it keeps a full 8 s, not the top
    // strip's glance, and leaves only after the last of it.
    await ui.advance(7_999);
    expect(ui.button("More options")).not.toBeNull();
    await ui.advance(1);
    expect(ui.button("More options")).toBeNull();
    expect(ui.button("Open display options")).toBeNull();
    // The glass handle brings it back.
    await ui.press("Show controls");
    expect(ui.button("More options")).not.toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("holds the bar while a window request is pending and starts a fresh wait when it clears", async () => {
  vi.useFakeTimers();
  try {
    const share = {
      phase: "sharing" as const,
      target: "screen" as const,
      displayId: "a",
      picture: { width: 900, height: 600 },
    };
    current = session({
      pendingWindow: { macId: "mac-1", owner: "attempt-a" },
      share,
    });
    await using ui = await renderStage({ autoTuckControls: true });
    expect(ui.button("Open display options")).not.toBeNull();
    // A pending window request holds the chrome past the 4 s wait.
    await ui.advance(20_000);
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();

    // Clearing the request releases the hold and starts a full fresh wait.
    current = session({ pendingWindow: null, share });
    await ui.rerender();
    await ui.advance(3_999);
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    await ui.advance(1);
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.button("Show controls")).not.toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("keeps the controls visible by default: no idle wait hides them", async () => {
  vi.useFakeTimers();
  try {
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 900, height: 600 },
      },
    });
    await using ui = await renderStage();
    // Both old waits (4 s top strip, 8 s rail) pass with the controls up.
    await ui.advance(60_000);
    expect(ui.button("More options")).not.toBeNull();
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("hides the controls from More and brings them back from the one icon handle", async () => {
  vi.useFakeTimers();
  try {
    current = session({
      share: {
        phase: "sharing",
        target: "screen",
        displayId: "a",
        picture: { width: 900, height: 600 },
      },
    });
    await using ui = await renderStage();
    await ui.press("Hide controls");
    expect(ui.button("More options")).toBeNull();
    expect(ui.button("Open display options")).toBeNull();
    const handle = ui.button("Show controls");
    expect(handle).not.toBeNull();
    // Icon only: the label is for assistive tech, never drawn text.
    expect(handle!.textContent).toBe("");
    await ui.press("Show controls");
    expect(ui.button("More options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("stages a stalled window start, offers Try again, and a late picture removes both", async () => {
  vi.useFakeTimers();
  try {
    current = session({ share: { phase: "starting", target: "window" } });
    await using ui = await renderStage();
    expect(ui.text()).not.toContain("Check that the Mac is awake and still sharing.");
    expect(ui.button("Try again")).toBeNull();

    await ui.advance(14_000);
    expect(ui.text()).not.toContain("Check that the Mac is awake and still sharing.");
    expect(ui.button("Try again")).toBeNull();

    await ui.advance(1_000);
    expect(ui.text()).toContain("Check that the Mac is awake and still sharing.");
    await ui.press("Try again");
    expect(harness.restarts).toBe(1);

    // A late picture ends the wait: no guidance and no Try again stay behind.
    current = session({
      share: {
        phase: "sharing",
        target: "window",
        app: "Xcode",
        title: "MirrorStage.tsx",
        picture: { width: 100, height: 100 },
      },
    });
    await ui.rerender();
    expect(ui.text()).not.toContain("Check that the Mac is awake and still sharing.");
    expect(ui.button("Try again")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("names a chosen window that sends nothing, with both ways out, until a frame", async () => {
  current = session({ share: null, windowWait: { app: "Safari", ageMs: 0, reason: null } });
  await using ui = await renderStage();
  expect(ui.text()).not.toContain("Safari is not sending a picture yet");
  expect(ui.button("Choose another window")).toBeNull();

  current = session({ share: null, windowWait: { app: "Safari", ageMs: 15_000, reason: null } });
  await ui.rerender();
  expect(ui.text()).toContain("Safari is not sending a picture yet");
  await ui.press("Try again");
  expect(harness.retries).toBe(1);
  await ui.press("Choose another window");
  expect(harness.chooseAnother).toBe(1);

  // The Mac's own reason replaces the timeout line.
  current = session({
    share: null,
    windowWait: { app: "Safari", ageMs: 15_000, reason: "minimized" },
  });
  await ui.rerender();
  expect(ui.text()).toContain("The window is minimized on the Mac.");
  expect(ui.text()).not.toContain("Safari is not sending a picture yet");

  // The first frame clears the line and both actions.
  current = session({
    share: {
      phase: "sharing",
      target: "window",
      app: "Safari",
      title: "Docs",
      picture: { width: 100, height: 100 },
    },
  });
  await ui.rerender();
  expect(ui.text()).not.toContain("Safari is not sending a picture yet");
  expect(ui.button("Choose another window")).toBeNull();
});

it("never offers Try again for a stalled screen start", async () => {
  vi.useFakeTimers();
  try {
    current = session({ share: { phase: "starting", target: "screen" } });
    await using ui = await renderStage();
    await ui.advance(15_000);
    expect(ui.text()).toContain("Check that the Mac is awake and still sharing.");
    expect(ui.button("Try again")).toBeNull();
  } finally {
    vi.useRealTimers();
  }
});

it("mounts the session microphone from the Mac's publication and sends its command", async () => {
  harness.width = 320;
  const setMirrorAudio = vi.fn(async () => null);
  const share = {
    phase: "sharing" as const,
    target: "screen" as const,
    displayId: "a",
    picture: { width: 100, height: 100 },
  };
  const micSources = {
    screen: {
      ...sources.screen,
      mirrorAudio: { revision: "audio-1", sound: "off" as const, mic: "on" as const },
    },
    window: { offered: false },
  };
  current = session({
    share,
    sources: micSources,
    sourcePublication: micSources,
    setMirrorAudio,
  });
  await using ui = await renderStage();

  // The Mac said armed: the one icon reads on and a tap sends the disarm.
  expect(ui.button("Microphone on")).not.toBeNull();
  expect(harness.announce).not.toHaveBeenCalled();
  await ui.press("Microphone on");
  expect(setMirrorAudio).toHaveBeenCalledWith("microphone.disarm", false);

  // The Mac stops it: the plain icon returns, and the fallback is announced
  // once rather than drawn as chrome text.
  const offSources = {
    ...micSources,
    screen: {
      ...micSources.screen,
      mirrorAudio: { ...micSources.screen.mirrorAudio, mic: "off" as const },
    },
  };
  current = session({
    share,
    sources: offSources,
    sourcePublication: offSources,
    setMirrorAudio,
  });
  await ui.rerender();
  expect(ui.button("Microphone")).not.toBeNull();
  expect(harness.announce).toHaveBeenCalledOnce();
  expect(harness.announce).toHaveBeenCalledWith("This device's microphone stopped");
  // The same sentence is now drawn, not only spoken.
  expect(ui.text()).toContain("This device's microphone stopped");

  // The same off publication again is not a second stop.
  await ui.rerender();
  expect(harness.announce).toHaveBeenCalledOnce();

  // Back on, then another phone takes it: the Mac keeps mic off and adds the
  // replaced notice, so the fallback names the takeover, not a plain stop.
  const onAgainSources = {
    ...offSources,
    screen: {
      ...offSources.screen,
      mirrorAudio: { ...offSources.screen.mirrorAudio, mic: "on" as const },
    },
  };
  current = session({
    share,
    sources: onAgainSources,
    sourcePublication: onAgainSources,
    setMirrorAudio,
  });
  await ui.rerender();
  expect(ui.button("Microphone on")).not.toBeNull();
  expect(harness.announce).toHaveBeenCalledOnce();
  const replacedSources = {
    ...onAgainSources,
    screen: {
      ...onAgainSources.screen,
      mirrorAudio: {
        ...onAgainSources.screen.mirrorAudio,
        mic: "off" as const,
        micNotice: "replaced" as const,
      },
    },
  };
  current = session({
    share,
    sources: replacedSources,
    sourcePublication: replacedSources,
    setMirrorAudio,
  });
  await ui.rerender();
  expect(harness.announce).toHaveBeenCalledTimes(2);
  expect(harness.announce).toHaveBeenLastCalledWith("Another device took the microphone");
  expect(ui.text()).toContain("Another device took the microphone");

  // The button's on command is the arm string, not the older mic feature.
  await ui.press("Microphone");
  expect(setMirrorAudio).toHaveBeenLastCalledWith("microphone.arm", true);

  // The vertical side bar lists only the spec's items: the microphone is a
  // More row there, never a bar glyph of its own.
  harness.width = 844;
  harness.height = 390;
  harness.metrics = {
    width: 844,
    height: 390,
    hasHinge: true,
    horizontalSizeClass: "regular",
    verticalBarEdge: "right",
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    reservedRegions: [],
  };
  await ui.rerender();
  expect(ui.button("Microphone")).toBeNull();
});

it("sends one arm for a double tap before the Mac answers", async () => {
  harness.width = 320;
  const setMirrorAudio = vi.fn(async () => null);
  const micSources = {
    screen: {
      ...sources.screen,
      mirrorAudio: { revision: "audio-1", sound: "off" as const, mic: "off" as const },
    },
    window: { offered: false },
  };
  current = session({
    share: {
      phase: "sharing",
      target: "screen",
      displayId: "a",
      picture: { width: 100, height: 100 },
    },
    sources: micSources,
    sourcePublication: micSources,
    setMirrorAudio,
  });
  await using ui = await renderStage();

  // The first tap records arming before the Mac publishes it, so the second
  // tap of a fast double tap finds the button pending and sends nothing.
  await ui.press("Microphone");
  await ui.press("Microphone");
  expect(setMirrorAudio).toHaveBeenCalledOnce();
  expect(setMirrorAudio).toHaveBeenCalledWith("microphone.arm", true);
});

it("names a phone denial and a trust refusal in the notice line", async () => {
  harness.width = 320;
  const share = {
    phase: "sharing" as const,
    target: "screen" as const,
    displayId: "a",
    picture: { width: 100, height: 100 },
  };
  const micSources = {
    screen: {
      ...sources.screen,
      mirrorAudio: { revision: "audio-1", sound: "off" as const, mic: "denied" as const },
    },
    window: { offered: false },
  };
  current = session({
    share,
    sources: micSources,
    sourcePublication: micSources,
    // The Mac's refusal also fails the command with its generic bridge line.
    setMirrorAudio: async () => "This Mac is not offering that.",
  });
  await using ui = await renderStage();

  // A refused state nobody asked for is the phone's own denial.
  expect(ui.text()).toContain("Microphone access was denied");

  // An arm answered with denied is the Mac's one-time trust question, and
  // the generic bridge line never replaces the specific one.
  await ui.press("Microphone");
  expect(ui.text()).toContain("The Mac needs microphone permission");
  expect(ui.text()).not.toContain("This Mac is not offering that.");
});

it("keeps the mic pending while the Mac answers, and frees it when it never does", async () => {
  vi.useFakeTimers();
  try {
    harness.width = 320;
    // The keyboard holds the chrome up, so the long waits below never tuck
    // the button away before the timeout under test.
    harness.keyboardHeight = 200;
    const setMirrorAudio = vi.fn(async () => null);
    const share = {
      phase: "sharing" as const,
      target: "screen" as const,
      displayId: "a",
      picture: { width: 100, height: 100 },
    };
    const micSources = (mic: "off" | "pending" | "denied") => ({
      screen: {
        ...sources.screen,
        mirrorAudio: { revision: "audio-1", sound: "off" as const, mic },
      },
      window: { offered: false },
    });
    current = session({
      share,
      sources: micSources("off"),
      sourcePublication: micSources("off"),
      setMirrorAudio,
    });
    await using ui = await renderStage();

    // No answer: the short wait frees the button.
    await ui.press("Microphone");
    expect(ui.button("Microphone")?.disabled).toBe(true);
    // Past the local wait, still inside the chrome's idle window.
    await ui.advance(3_100);
    expect(ui.button("Microphone")?.disabled).toBe(false);

    // A denial that arrives after the wait still belongs to the arm: it is
    // the Mac's trust question, not a plain denial.
    const denied = micSources("denied");
    current = session({ share, sources: denied, sourcePublication: denied, setMirrorAudio });
    await ui.rerender();
    expect(ui.text()).toContain("The Mac needs microphone permission");

    // The Mac takes the next ask: its sheet may stay open, so the button
    // stays pending past the local timeout instead of looking idle.
    await ui.press("Microphone");
    const pending = micSources("pending");
    current = session({
      share,
      sources: pending,
      sourcePublication: pending,
      setMirrorAudio,
    });
    await ui.rerender();
    await ui.advance(10_000);
    expect(ui.button("Microphone")?.disabled).toBe(true);

    // A plain off after pending is the Mac's answer: the button goes idle.
    const off = micSources("off");
    current = session({ share, sources: off, sourcePublication: off, setMirrorAudio });
    await ui.rerender();
    expect(ui.button("Microphone")?.disabled).toBe(false);
  } finally {
    vi.useRealTimers();
  }
});

it("shows the bridge line when a mic command fails without a microphone notice", async () => {
  harness.width = 320;
  let resolveAudio: ((message: string | null) => void) | null = null;
  const setMirrorAudio = vi.fn(
    () =>
      new Promise<string | null>((resolve) => {
        resolveAudio = resolve;
      }),
  );
  const micSources = {
    screen: {
      ...sources.screen,
      mirrorAudio: { revision: "audio-1", sound: "off" as const, mic: "off" as const },
    },
    window: { offered: false },
  };
  current = session({
    share: {
      phase: "sharing",
      target: "screen",
      displayId: "a",
      picture: { width: 100, height: 100 },
    },
    sources: micSources,
    sourcePublication: micSources,
    setMirrorAudio,
  });
  await using ui = await renderStage();

  await ui.press("Microphone");
  expect(ui.text()).not.toContain("This Mac is not offering that.");
  await act(async () => {
    resolveAudio!("This Mac is not offering that.");
  });
  expect(ui.text()).toContain("This Mac is not offering that.");
});

it("frees a disarm that never gets an answer and keeps the next tap a disarm", async () => {
  vi.useFakeTimers();
  try {
    harness.width = 320;
    // The keyboard holds the chrome up while the timeout under test runs.
    harness.keyboardHeight = 200;
    const setMirrorAudio = vi.fn(async () => null);
    const share = {
      phase: "sharing" as const,
      target: "screen" as const,
      displayId: "a",
      picture: { width: 100, height: 100 },
    };
    const micSources = {
      screen: {
        ...sources.screen,
        mirrorAudio: { revision: "audio-1", sound: "off" as const, mic: "on" as const },
      },
      window: { offered: false },
    };
    current = session({
      share,
      sources: micSources,
      sourcePublication: micSources,
      setMirrorAudio,
    });
    await using ui = await renderStage();

    await ui.press("Microphone on");
    expect(setMirrorAudio).toHaveBeenCalledWith("microphone.disarm", false);
    expect(ui.button("Microphone")?.disabled).toBe(true);
    await ui.advance(3_100);
    expect(ui.button("Microphone")?.disabled).toBe(false);

    await ui.press("Microphone");
    expect(setMirrorAudio).toHaveBeenCalledTimes(2);
    expect(setMirrorAudio).toHaveBeenLastCalledWith("microphone.disarm", false);
    expect(ui.button("Microphone")?.disabled).toBe(true);
  } finally {
    vi.useRealTimers();
  }
});

it("names an unsolicited denial while live and repeats it after the notice clears", async () => {
  vi.useFakeTimers();
  try {
    harness.width = 320;
    harness.keyboardHeight = 200;
    const share = {
      phase: "sharing" as const,
      target: "screen" as const,
      displayId: "a",
      picture: { width: 100, height: 100 },
    };
    const micSources = (mic: "on" | "denied") => ({
      screen: {
        ...sources.screen,
        mirrorAudio: { revision: "audio-1", sound: "off" as const, mic },
      },
      window: { offered: false },
    });
    const setMirrorAudio = vi.fn(async () => null);
    const live = micSources("on");
    current = session({ share, sources: live, sourcePublication: live, setMirrorAudio });
    await using ui = await renderStage();
    expect(ui.button("Microphone on")).not.toBeNull();

    // A refusal arriving while the Mac had confirmed on still stops the input
    // and names the phone's denial.
    const denied = micSources("denied");
    current = session({ share, sources: denied, sourcePublication: denied, setMirrorAudio });
    await ui.rerender();
    expect(ui.button("Microphone")).not.toBeNull();
    expect(ui.text()).toContain("Microphone access was denied");

    // Let the stage's notice line clear, then show the same denial again: the
    // Mac's cleared notice may speak again.
    await ui.advance(8_100);
    expect(ui.text()).not.toContain("Microphone access was denied");
    const backOn = micSources("on");
    current = session({ share, sources: backOn, sourcePublication: backOn, setMirrorAudio });
    await ui.rerender();
    expect(ui.button("Microphone on")).not.toBeNull();
    current = session({ share, sources: denied, sourcePublication: denied, setMirrorAudio });
    await ui.rerender();
    expect(ui.text()).toContain("Microphone access was denied");
  } finally {
    vi.useRealTimers();
  }
});

it("confirms before leaving a live Mirror session to send files", async () => {
  await using ui = await renderStage();
  await ui.press("More options");
  expect(ui.button("Send File to Mac…")).not.toBeNull();

  // The first tap only asks: the menu stays and no send starts.
  await ui.press("Send File to Mac…");
  expect(harness.send.begins).toHaveLength(0);
  expect(harness.send.dialog).not.toBeNull();

  // Cancel leaves the menu as it was and starts nothing.
  await act(async () => harness.send.dialog!.onCancel?.());
  expect(harness.send.begins).toHaveLength(0);
  expect(current.stopAndDisconnect).not.toHaveBeenCalled();
  expect(ui.button("Send File to Mac…")).not.toBeNull();

  // Confirm releases the Mirror route first, then opens Send Files.
  await ui.press("Send File to Mac…");
  await act(async () => {
    harness.send.dialog!.onConfirm?.();
  });
  expect(current.stopAndDisconnect).toHaveBeenCalledOnce();
  expect(harness.send.begins).toHaveLength(1);
  expect(harness.send.dispatch).toHaveBeenCalledOnce();
  expect(harness.send.dispatch.mock.calls[0]![0]).toMatchObject({
    type: "replace",
    name: "SendFiles",
  });
});

it("judges a Windows press only from the publication the Mac holds", async () => {
  const empty = {
    screen: { offered: false, canControl: false, displays: [] },
    window: { offered: false },
  };
  current = session({
    share: null,
    sources: empty,
    sourcePublication: null,
    error: "The Mac is not offering a mirror right now.",
  });
  await using ui = await renderStage({ intent: "window" });
  // A substituted empty catalog is not a publication: no window dead end.
  expect(ui.text()).not.toContain("No window to share");
  expect(ui.text()).not.toContain("The Mac isn’t offering a window right now.");
  expect(ui.text()).toContain("The Mac is not offering a mirror right now.");

  // A held empty catalog is a fact: the window problem names it and keeps the
  // session's mirror line off the panel.
  current = session({
    share: null,
    sources: empty,
    sourcePublication: empty,
    error: "The Mac is not offering a mirror right now.",
  });
  await ui.rerender();
  expect(ui.text()).toContain("No window to share");
  expect(ui.text()).toContain("The Mac isn’t offering a window right now.");
  expect(ui.text()).not.toContain("The Mac is not offering a mirror right now.");
});

it("keeps the session error when a Windows press shows another problem", async () => {
  const locked = { ...sources, unavailable: "macLocked" as const };
  current = session({
    share: { phase: "none" },
    sources: locked,
    sourcePublication: locked,
    error: "The Mac is busy.",
  });
  await using ui = await renderStage({ intent: "window" });
  expect(ui.text()).toContain("The Mac is locked");
  expect(ui.text()).not.toContain("No window to share");
  expect(ui.text()).toContain("The Mac is busy.");
});
