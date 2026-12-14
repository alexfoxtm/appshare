import { act, type ReactNode, type RefObject } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  HostSettings,
  QualityChange,
  RouteShareSelection,
  ShareState,
  Sources,
  Viewport,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorStage } from "./MirrorStage";

const environment = vi.hoisted(() => ({
  screenReader: true,
  posture: null as {
    orientation: "horizontal" | "vertical";
    bent: boolean | null;
    rect: { x: number; y: number; width: number; height: number };
  } | null,
}));

const native = vi.hoisted(() => ({
  getConnectionState: vi.fn(),
  getSources: vi.fn<() => Promise<Sources>>(),
  getShareState: vi.fn<() => Promise<ShareState>>(),
  endRouteFocus: vi.fn(),
  stopSharingRoute: vi.fn<(owner: string) => Promise<void>>(),
  disconnectRoute: vi.fn<(owner: string) => Promise<void>>(),
  shareRoute:
    vi.fn<(owner: string, focus: string, selection: RouteShareSelection) => Promise<void>>(),
  requestRouteControl: vi.fn<(owner: string, focus: string, revision: string) => Promise<void>>(),
  stopRouteControl: vi.fn<(owner: string, focus: string, revision: string) => Promise<void>>(),
  setRouteKeyboard:
    vi.fn<(owner: string, focus: string, visible: boolean, revision: string) => Promise<void>>(),
  requestWindowChoices: vi.fn<(options?: { page?: number }) => Promise<WindowOffer>>(),
  getHostSettings: vi.fn<() => Promise<HostSettings>>(),
  changeQuality: vi.fn<(bitrate: number | null) => Promise<QualityChange>>(),
  addListener: vi.fn(),
}));

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
  dismiss: vi.fn<(onClose: () => void) => void>(),
  focus: vi.fn(),
  announce: vi.fn(),
  measure: vi.fn<(callback: (x: number, y: number, w: number, h: number) => void) => void>(),
  viewport: null as ((viewport: Viewport) => void) | null,
}));

let live = false;
let owner = "fixture-owner";
const connected = () => ({
  phase: "connected",
  macId: "fixture-mac",
  macName: "Studio",
  route: "network",
  owner,
});

function emitNative(event: string, value: unknown) {
  for (const [name, listener] of native.addListener.mock.calls) {
    if (name === event) listener(value);
  }
}

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ appearance: { baseFontSize: 16 } }),
}));
vi.mock("expo", () => ({
  requireNativeView:
    () =>
    (props: {
      accessibilityLabel?: string;
      onViewportChange?: (event: { nativeEvent: Viewport }) => void;
    }) => {
      captured.viewport = props.onViewportChange
        ? (viewport) => props.onViewportChange!({ nativeEvent: viewport })
        : null;
      return <div role="img" aria-label={props.accessibilityLabel} />;
    },
  requireOptionalNativeModule: () => ({
    ...native,
    prepareHomeRoute: async () => owner,
    releaseRoute: async () => {},
    connectRoute: async () => {
      live = true;
      emitNative("onConnectionStateChanged", connected());
      emitNative("onSourcesChanged", await native.getSources());
    },
    beginRouteFocus: () => "fixture-focus",
  }),
}));

vi.mock("react-native", () => {
  const Container = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  return {
    View: Container,
    Animated: { View: Container },
    ScrollView: ({ children, ref }: { children: ReactNode; ref?: RefObject<unknown> }) => (
      <div
        ref={(node) => {
          if (ref)
            ref.current = node && {
              getNativeScrollRef: () => ({ measureInWindow: captured.measure }),
            };
        }}
      >
        {children}
      </div>
    ),
    ActivityIndicator: () => null,
    Platform: { OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios" },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => environment.screenReader,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: captured.focus,
      announceForAccessibility: captured.announce,
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: { addEventListener: () => ({ remove() {} }) },
    useWindowDimensions: () => ({ width: 390, height: 844, fontScale: 1 }),
    Pressable: ({
      accessibilityLabel,
      accessibilityState,
      ref,
      children,
      disabled,
      onPress,
    }: {
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean };
      ref?: RefObject<unknown>;
      children?: ReactNode | (() => ReactNode);
      disabled?: boolean;
      onPress?: () => void;
    }) => (
      <button
        ref={(node) => {
          if (ref) ref.current = node && { measureInWindow: captured.measure };
          if (node && onPress) captured.presses.set(node, onPress);
        }}
        aria-label={accessibilityLabel}
        aria-selected={accessibilityState?.selected}
        disabled={disabled}
        onClick={onPress}
      >
        {typeof children === "function" ? children() : children}
      </button>
    ),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = { addListener: () => () => {} };
  return { useNavigation: () => navigation };
});
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));
vi.mock("react-native-keyboard-controller", () => ({ useKeyboardState: () => 0 }));
vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button aria-label={label} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/GlassSurface", () => ({
  // Keeps the card's geometry: the anchored card's left/width are the only way
  // to see which side of a fold it lands on.
  GlassSurface: ({
    children,
    style,
    accessibilityLabel,
  }: {
    children: ReactNode;
    style?: unknown;
    accessibilityLabel?: string;
  }) => {
    const flat = Array.isArray(style)
      ? Object.assign(
          {},
          ...style.map((entry) => (entry && typeof entry === "object" ? entry : {})),
        )
      : style;
    const { position, left, width } = (flat ?? {}) as {
      position?: "absolute" | "relative" | "fixed" | "static" | "sticky";
      left?: number;
      width?: number;
    };
    return (
      <div aria-label={accessibilityLabel} style={{ position, left, width }}>
        {children}
      </div>
    );
  },
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children, onClose }: { children: ReactNode; onClose: () => void }) => {
    captured.dismiss(onClose);
    return <section role="dialog">{children}</section>;
  },
}));
vi.mock("./useMirrorKeyboardLift", () => ({ useMirrorKeyboardLift: () => 0 }));
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => environment.posture }));
vi.mock("./MirrorControlCapsule", () => ({
  MIRROR_CAPSULE_HEIGHT: 56,
  MIRROR_CAPSULE_IDLE_MS: 5_000,
  MIRROR_DOCKED_TOP_PAD: 12,
  MirrorControlCapsule: (props: {
    displayName: string;
    onOpenDisplay: () => void;
    disconnect: () => Promise<string | null>;
    disconnecting: boolean;
    keyboard?: { checked: boolean; disabled: boolean; onToggle: () => void };
    zoomSlot?: ReactNode;
  }) => (
    <div role="toolbar" aria-label="Mirror controls">
      <button aria-label="Open display options" onClick={props.onOpenDisplay}>
        {props.displayName}
      </button>
      {props.keyboard ? (
        <button
          role="switch"
          aria-label="Keyboard"
          disabled={props.keyboard.disabled}
          onClick={props.keyboard.onToggle}
        />
      ) : null}
      {props.zoomSlot}
      <button
        aria-label="Disconnect"
        disabled={props.disconnecting}
        onClick={() => void props.disconnect()}
      />
    </div>
  ),
  MirrorControlHandle: ({ onShow }: { onShow: () => void }) => (
    <button aria-label="Show controls" onClick={onShow} />
  ),
}));

const available: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: true },
  siblings: [{ windowId: 12, app: "Editor", title: "Stale entry" }],
};
const offeredWindow: WindowOffer = {
  offerId: "fixture-offer",
  phase: "ready",
  catalog: "running",
  choices: [{ id: "fixture-choice", app: "Editor", title: "Draft", kind: "window" }],
  page: 0,
  pageCount: 2,
};

async function openPopover() {
  vi.resetAllMocks();
  live = false;
  owner = "fixture-owner";
  captured.viewport = null;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  native.getConnectionState.mockImplementation(async () =>
    live ? connected() : { phase: "idle" },
  );
  let emit!: (sources: Sources) => void;
  let share!: (state: ShareState) => void;
  let hostSettings!: (settings: HostSettings) => void;
  native.addListener.mockImplementation((event, listener) => {
    if (event === "onSourcesChanged") emit = listener;
    if (event === "onShareStateChanged") share = listener;
    if (event === "onHostSettingsChanged") hostSettings = listener;
    return { remove() {} };
  });
  native.getSources.mockResolvedValue(available);
  native.getShareState.mockResolvedValue({ phase: "none" });
  native.getHostSettings.mockResolvedValue({ supported: false });
  native.changeQuality.mockImplementation(async (bitrate) => ({
    requested: bitrate ?? 15_000_000,
    applied: true,
    settings: hostSettingsState(bitrate ?? 15_000_000, { pinnedBitrate: bitrate }),
  }));
  native.stopSharingRoute.mockResolvedValue(undefined);
  native.disconnectRoute.mockResolvedValue(undefined);
  native.shareRoute.mockResolvedValue(undefined);
  native.requestWindowChoices.mockResolvedValue(offeredWindow);
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () =>
    root.render(
      <MirrorStage
        macId="fixture-mac"
        revision="fixture-revision"
        active
        isRouteActive={() => true}
        subscribeToRouteInactive={() => () => {}}
        onClose={() => {}}
      />,
    ),
  );
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const press = (label: string) => act(async () => button(label)!.click());
  await press("Open display options");
  return {
    button,
    press,
    emit: (sources: Sources) => emit(sources),
    share: (state: ShareState) => share(state),
    emitHostSettings: (settings: HostSettings) => hostSettings(settings),
    card: () => container.querySelector<HTMLElement>('[aria-label="Display options"]'),
    emitViewport(viewport: Viewport) {
      captured.viewport?.(viewport);
    },
    toolbars: () => [...container.querySelectorAll<HTMLElement>('[role="toolbar"]')],
    async reconnect(nextOwner: string, sources: Sources) {
      live = false;
      await act(async () =>
        emitNative("onConnectionStateChanged", {
          phase: "closed",
          reason: "cancelled",
          macId: "fixture-mac",
          willRetry: false,
        }),
      );
      owner = nextOwner;
      native.getSources.mockResolvedValue(sources);
      await press("Retry");
      await press("Open display options");
    },
    container,
    callback: (label: string) => captured.presses.get(button(label)!)!,
    sheet: () => container.querySelector('[role="dialog"]'),
    reoffer() {
      emit({ ...available, window: { offered: false } });
      emit(available);
    },
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

it("retires an open chooser at delivery even when React batches the revoke and reoffer", async () => {
  await using ui = await openPopover();
  const launch = "Share a window";
  await ui.press(launch);
  const paginate = ui.callback("Load more windows");
  const pick = ui.callback("Share Editor, Draft");
  const dismiss = captured.dismiss.mock.lastCall![0];
  const late = Promise.withResolvers<WindowOffer>();
  native.requestWindowChoices.mockReturnValueOnce(late.promise);
  await act(async () => paginate());
  native.requestWindowChoices.mockResolvedValue({ ...offeredWindow, choices: [] });
  await act(async () => {
    ui.callback("Share Editor, Stale entry")();
    ui.reoffer();
    paginate();
  });
  expect(native.requestWindowChoices.mock.calls).toStrictEqual([[{ page: 0 }], [{ page: 1 }]]);
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  expect(ui.button(launch)).not.toBeNull();

  native.requestWindowChoices.mockResolvedValueOnce({
    ...offeredWindow,
    offerId: "fresh",
    choices: [{ ...offeredWindow.choices[0]!, id: "new", title: "New draft" }],
  });
  await ui.press(launch);
  await act(async () => {
    late.resolve({ ...offeredWindow, page: 1 });
    paginate();
    pick();
    dismiss();
  });
  expect(native.requestWindowChoices).toHaveBeenCalledTimes(3);
  expect(native.requestWindowChoices).toHaveBeenLastCalledWith({ page: 0 });
  expect(ui.button("Share Editor, Draft")).toBeNull();
  expect(native.shareRoute).not.toHaveBeenCalled();
  await ui.press("Share Editor, New draft");
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "windowChoice",
    offerId: "fresh",
    choiceId: "new",
  });
});

it("drops queued focus, stale presses and dismissals before the reoffer commits", async () => {
  await using ui = await openPopover();
  const launch = "Share a window";
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  vi.stubGlobal("requestAnimationFrame", frame);
  await ui.press(launch);
  await act(async () => captured.dismiss.mock.lastCall![0]());
  const restore = frame.mock.lastCall![0];
  const oldPress = ui.callback(launch);
  await act(async () => {
    ui.reoffer();
    restore(0);
    oldPress();
  });
  expect(captured.measure).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  await ui.press(launch);
  await act(async () => captured.dismiss.mock.lastCall![0]());
  frame.mock.lastCall![0](0);
  captured.measure.mock.lastCall![0](0, 0, 100, 50);
  const finish = captured.measure.mock.lastCall![0];
  await act(async () => {
    ui.reoffer();
    finish(0, 0, 100, 100);
  });
  expect(captured.focus).not.toHaveBeenCalled();
  await ui.press(launch);
  const pick = ui.callback("Share Editor, Draft");
  const close = captured.dismiss.mock.lastCall![0];
  frame.mockClear();
  await act(async () => {
    ui.reoffer();
    pick();
    close();
  });
  expect(frame).not.toHaveBeenCalled();
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(ui.sheet()).toBeNull();
  await act(async () => {
    ui.callback("Start screen mirror")();
    ui.reoffer();
  });
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    displayId: undefined,
  });
});

const screens = {
  ...available,
  screen: {
    ...available.screen,
    displays: [
      { id: "a", name: "Studio" },
      { id: "b", name: "Desk" },
      { id: "c", name: "Desk" },
    ],
  },
};
const sharing = {
  phase: "sharing",
  target: "screen",
  picture: { width: 900, height: 600 },
} as const;

/** The Mac's host settings as kind 16 reports them. */
const hostSettingsState = (
  bitrate: number,
  extra: Partial<Extract<HostSettings, { supported: true }>> = {},
): HostSettings => ({
  supported: true,
  bitrate,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: bitrate / 1_000_000 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000],
  ...extra,
});

it("keeps the accepted screen through overlapping taps and early catalog changes", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockClear().mockReturnValueOnce(frame.promise);
  native.getConnectionState.mockClear();
  const first = ui.callback("1. Desk");
  const second = ui.callback("2. Desk");
  await act(async () => {
    first();
    second();
  });
  expect(native.getConnectionState).toHaveBeenCalledTimes(1);
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    displayId: "b",
  });
  await act(async () => {
    ui.emit({
      ...screens,
      screen: {
        ...screens.screen,
        currentDisplayId: "b",
        displays: [screens.screen.displays[0]!, { id: "b", name: "Renamed" }],
      },
    });
  });
  const picture = () => ui.container.querySelector('[role="img"]')?.getAttribute("aria-label");
  expect(ui.button("Open display options")?.textContent).toBe("Studio");
  expect(picture()).toBe("Mac screen, Studio");
  expect(ui.button("Studio, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.container.textContent).toContain("Switching to 1. Desk…");
  expect(ui.button("Renamed")?.disabled).toBe(true);
  await act(async () => frame.resolve());
  expect(ui.button("Open display options")?.textContent).toBe("1. Desk");
  expect(picture()).toBe("Mac screen, 1. Desk");
  expect(ui.button("Renamed, selected")?.getAttribute("aria-selected")).toBe("true");
  expect(ui.container.textContent).not.toContain("Switching to");
});

it("keeps the prior picture on rejection and admits a fresh selection", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  native.shareRoute.mockRejectedValueOnce({ code: "notOffered", message: "raw" });
  await ui.press("2. Desk");
  expect(ui.container.textContent).toContain("The Mac is not offering a mirror right now.");
  expect(ui.container.textContent).not.toContain("raw");
  expect(ui.button("Studio, selected")?.disabled).toBe(false);
  await ui.press("1. Desk");
  expect(ui.button("1. Desk, selected")?.disabled).toBe(false);
});

const requestWindow = "Choose a window";
const waiting = "Loading windows…";
const macOffer: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: false, devicePicker: true },
  siblings: [],
};
const pending: Sources = {
  screen: { offered: false, canControl: false, displays: [] },
  window: { offered: false },
  siblings: [],
};
const choiceOffer: Sources = {
  ...pending,
  window: {
    offered: false,
    offer: {
      offerId: "71aaadc2-9524-4315-8610-aec757b8fc6f",
      phase: "ready",
      catalog: "running",
      page: 0,
      pageCount: 1,
      choices: [
        {
          id: "4b75a75c-b0a3-4899-bddc-f0d3289847d8",
          app: "Fixture",
          title: "Draft",
          kind: "window",
        },
      ],
    },
  },
};
const approved: ShareState = {
  phase: "sharing",
  target: "window",
  app: "Fixture",
  title: "Approved sample",
  picture: { width: 640, height: 480 },
};

it("chooses one exact window on the paired device and waits for its own visible picture", async () => {
  await using ui = await openPopover();
  expect(ui.button(requestWindow)).toBeNull();
  await act(async () => ui.emit(macOffer));
  expect(ui.button("Share a window")).toBeNull();
  expect(ui.button("Start screen mirror")).not.toBeNull();
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "macWindow",
  });
  expect(native.requestWindowChoices).not.toHaveBeenCalled();
  await act(async () => {
    ui.emit(pending);
    ui.share({ phase: "starting", target: "window" });
  });
  expect(ui.container.textContent).toContain(waiting);
  expect(ui.button("Cancel")?.disabled).toBe(false);
  expect(ui.button("Disconnect")?.disabled).toBe(false);
  await act(async () => ui.emit(choiceOffer));
  const retained = ui.callback("Fixture, Draft");
  await ui.press("Fixture, Draft");
  await act(async () => retained());
  expect(native.shareRoute).toHaveBeenCalledTimes(2);
  expect(native.shareRoute).toHaveBeenLastCalledWith("fixture-owner", "fixture-focus", {
    target: "windowChoice",
    offerId: choiceOffer.window.offer!.offerId,
    choiceId: choiceOffer.window.offer!.choices[0]!.id,
  });
  const lateCancel = ui.callback("Cancel");
  await act(async () => ui.share(approved));
  expect(ui.container.innerHTML).not.toContain("Approved sample");
  expect(captured.announce).not.toHaveBeenCalledWith("Mirror is ready.");
  native.getShareState.mockResolvedValue(approved);
  await act(async () => frame.resolve());
  expect(ui.button("Cancel")).toBeNull();
  expect(captured.announce).toHaveBeenCalledWith("Mirror is ready.");
  expect(ui.button("Open display options")?.textContent).toBe("Fixture");
  expect(ui.container.querySelector('[role="img"]')?.getAttribute("aria-label")).toBe(
    "Mac window, Fixture — Approved sample",
  );
  await act(async () => lateCancel());
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
  await ui.press("Open display options");
  expect(ui.container.textContent).toContain("Fixture — Approved sample");
  expect(ui.button(requestWindow)).toBeNull();
  expect(ui.button("Start screen mirror")).toBeNull();
  await act(async () => ui.share({ phase: "ended", reason: "windowClosed" }));
  expect(ui.container.innerHTML).not.toContain("Approved sample");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(ui.container.textContent).toContain("The shared window closed.");
});

it("rejects invalid offers and fences a cancelled start and late ACK across a fresh View", async () => {
  await using ui = await openPopover();
  for (const window of [
    { offered: false },
    { offered: false, devicePicker: 1 },
    { offered: true, devicePicker: true },
  ]) {
    await act(async () => ui.emit({ ...macOffer, window } as Sources));
    expect(ui.button(requestWindow)).toBeNull();
    expect(ui.button("Share a window")).toBeNull();
  }
  await act(async () =>
    ui.emit({
      ...macOffer,
      screen: { ...macOffer.screen, canControl: true },
    }),
  );
  expect(ui.button(requestWindow)).toBeNull();
  await act(async () => ui.emit(macOffer));
  const stale = ui.callback(requestWindow);
  await act(async () => {
    ui.emit(pending);
    ui.emit(macOffer);
    stale();
  });
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(ui.button(requestWindow)).not.toBeNull();
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  await act(async () => {
    ui.emit(pending);
    ui.share({ phase: "starting", target: "window" });
  });
  await act(async () => ui.emit(choiceOffer));
  const staleChoice = ui.callback("Fixture, Draft");
  const cancel = ui.callback("Cancel");
  await ui.press("Cancel");
  expect(native.endRouteFocus).toHaveBeenCalledExactlyOnceWith("fixture-focus");
  expect(native.stopSharingRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  await ui.reconnect("fresh-owner", macOffer);
  await act(async () => {
    cancel();
    staleChoice();
    ui.share(approved);
    frame.resolve();
  });
  expect(native.stopSharingRoute).toHaveBeenCalledTimes(1);
  expect(native.shareRoute).toHaveBeenCalledTimes(1);
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(ui.container.innerHTML).not.toContain("Approved sample");
  expect(captured.announce).not.toHaveBeenCalledWith("Mirror is ready.");
  native.shareRoute.mockRejectedValueOnce({ code: "denied", message: "raw denial" });
  await ui.press(requestWindow);
  expect(ui.container.textContent).toContain("The Mac did not allow this.");
  expect(ui.container.textContent).not.toContain("raw denial");
  expect(ui.button("Cancel")).toBeNull();
  await ui.reconnect("last-owner", macOffer);
  const last = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(last.promise);
  await ui.press(requestWindow);
  await ui.press("Disconnect");
  expect(native.stopSharingRoute).toHaveBeenLastCalledWith("last-owner");
  expect(native.disconnectRoute).toHaveBeenCalledExactlyOnceWith("last-owner");
  await act(async () => last.resolve());
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(native.requestWindowChoices).not.toHaveBeenCalled();
});

const viewport: Viewport = {
  pictureReady: true,
  zoom: 2,
  minZoom: 1,
  coverZoom: 2,
  maxZoom: 10,
  canZoom: true,
  pan: { x: 0, y: 0 },
  pane: { width: 390, height: 500 },
  picture: { width: 900, height: 600 },
  fitted: { width: 390, height: 260 },
  visible: { x: 0, y: 0, width: 1, height: 1 },
  isFit: false,
  isCover: false,
  fitAvailable: true,
  gesture: "idle",
};

const activeControl: Sources = {
  ...screens,
  window: { offered: false },
  siblings: [],
  screen: {
    ...screens.screen,
    controlState: "active",
    controlRevision: "11111111-1111-4111-8111-111111111111",
    controlKeyboard: false,
  },
};

it("yields Keyboard and zoom to the Display card and tucks them together", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover();
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await ui.press("Close display options");
    await act(async () => ui.share(sharing));
    await act(async () => ui.emit(activeControl));
    await act(async () => ui.emitViewport(viewport));

    // Active control: one capsule toolbar carries Keyboard and the zoom trigger.
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Keyboard")).not.toBeNull();
    expect(ui.button("Zoom")).not.toBeNull();

    // Open zoom: every command joins that same toolbar, no second surface.
    await ui.press("Zoom");
    const toolbar = ui.toolbars()[0]!;
    for (const label of ["Zoom out", "Zoom in", "Fit screen", "Fill"]) {
      expect(toolbar.querySelector(`[aria-label="${label}"]`)).not.toBeNull();
    }

    // Open Display: its card takes the slot and retires Keyboard and zoom.
    await ui.press("Open display options");
    expect(ui.button("Close display options")).not.toBeNull();
    expect(ui.button("Studio, selected")).not.toBeNull();
    expect(ui.button("Keyboard")).toBeNull();
    expect(ui.button("Zoom")).toBeNull();
    expect(ui.button("Close zoom options")).toBeNull();

    // Close it: both controls return to the capsule.
    await ui.press("Close display options");
    expect(ui.button("Close display options")).toBeNull();
    expect(ui.button("Keyboard")).not.toBeNull();
    expect(ui.button("Zoom")).not.toBeNull();

    // Idle: the capsule tucks to the grip, taking Keyboard and zoom with it.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.toolbars()).toHaveLength(0);
    expect(ui.button("Keyboard")).toBeNull();
    expect(ui.button("Zoom")).toBeNull();

    // The grip brings the whole capsule back together.
    await ui.press("Show controls");
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Keyboard")).not.toBeNull();
    expect(ui.button("Zoom")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("shows the Mac's quality and sends one preset over the same session", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  const auto = ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps");
  expect(auto).not.toBeNull();
  expect(auto!.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("High, 25 Mbps")).not.toBeNull();

  await ui.press("High, 25 Mbps");
  expect(native.changeQuality).toHaveBeenCalledExactlyOnceWith(25_000_000);
  expect(ui.button("High, 25 Mbps")!.getAttribute("aria-selected")).toBe("true");
  // One session: a quality pick never shares, stops or reconnects anything.
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
});

it("keeps a refused preset unselected and says which one the Mac kept", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  native.changeQuality.mockResolvedValueOnce({
    requested: 150_000_000,
    applied: false,
    settings: hostSettingsState(15_000_000),
  });
  await ui.press("Extreme, 150 Mbps");
  expect(ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps")).not.toBeNull();
  expect(ui.button("Extreme, 150 Mbps")!.getAttribute("aria-selected")).toBe("false");
  expect(ui.card()!.textContent).toContain("The Mac kept Balanced; Extreme is not supported.");
});

it("keeps the quality section across a display change without touching the session", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  await act(async () => ui.emit(screens));
  expect(ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps")).not.toBeNull();
  expect(native.changeQuality).not.toHaveBeenCalled();
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("lays every quality row out on a book-fold pane, on one side of the crease", async () => {
  environment.posture = {
    orientation: "vertical",
    bent: true,
    rect: { x: 315, y: 0, width: 8, height: 844 },
  };
  try {
    await using ui = await openPopover();
    await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
    for (const label of [
      "Auto. The Mac's quality now: Balanced · 15 Mbps",
      "Low, 4 Mbps",
      "Efficient, 8 Mbps",
      "Balanced, 15 Mbps",
      "High, 25 Mbps",
      "Pro, 40 Mbps",
      "Ultra, 80 Mbps",
      "Extreme, 150 Mbps",
    ]) {
      expect(ui.button(label), label).not.toBeNull();
    }
    const card = ui.card()!;
    const x = Number.parseFloat(card.style.left || "0");
    const width = Number.parseFloat(card.style.width || "0");
    expect(width).toBeGreaterThan(0);
    expect(x + width <= 315 || x >= 323).toBe(true);
  } finally {
    environment.posture = null;
  }
});
