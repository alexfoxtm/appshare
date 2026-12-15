import {
  act,
  type ComponentProps,
  type CSSProperties,
  type ReactNode,
  type RefObject,
} from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type {
  CloseReason,
  HostSettings,
  QualityChange,
  RouteShareSelection,
  ShareState,
  Sources,
  Viewport,
  WindowOffer,
} from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorStage } from "./MirrorStage";
import {
  deriveControlRail,
  deriveMirrorLayout,
  derivePopoverSlot,
  type MirrorRect,
} from "./mirrorLayout.ts";

const environment = vi.hoisted(() => ({
  screenReader: true,
  /** One test mounts the real capsule; every other keeps the fast stand-in. */
  realCapsule: false,
  /** The route's interactive and foreground props (AppState is not driven here). */
  active: true,
  foreground: true,
  /** The drawn controls' keyboard-ride offset (the real hook's Animated.Value). */
  keyboardLift: 0,
  /** The lifted slot held during a hide; null follows the visible height. */
  keyboardReserved: null as number | null,
  window: { width: 390, height: 844 },
  insets: { top: 0, left: 0, right: 0, bottom: 0 },
  /** The gesture lane's trackpad deck rect; null is no deck. */
  inputDeck: null as MirrorRect | null,
  posture: null as {
    orientation: "horizontal" | "vertical";
    bent: boolean | null;
    rect: { x: number; y: number; width: number; height: number };
  } | null,
}));

/** RN style props as a DOM style object; only what the stage actually draws. */
const domStyles = vi.hoisted(() => {
  const flatten = (style: unknown): Record<string, unknown> | undefined => {
    if (Array.isArray(style)) {
      return style.reduce<Record<string, unknown>>(
        (flat, entry) => Object.assign(flat, flatten(entry)),
        {},
      );
    }
    return style && typeof style === "object"
      ? { ...(style as Record<string, unknown>) }
      : undefined;
  };
  return {
    toDom(style: unknown): Record<string, unknown> | undefined {
      const flat = flatten(style);
      if (flat === undefined) return undefined;
      const { transform, ...rest } = flat;
      if (Array.isArray(transform)) {
        rest.transform = transform
          .flatMap((entry) =>
            Object.entries(entry as Record<string, number | string>).map(([key, value]) =>
              key.startsWith("translate") && typeof value === "number"
                ? `${key}(${value}px)`
                : `${key}(${String(value)})`,
            ),
          )
          .join(" ");
      }
      return rest;
    },
  };
});

const native = vi.hoisted(() => ({
  getConnectionState: vi.fn(),
  getSources: vi.fn<() => Promise<Sources>>(),
  getShareState: vi.fn<() => Promise<ShareState>>(),
  fit: vi.fn(),
  fill: vi.fn(),
  zoomBy: vi.fn(),
  endRouteFocus: vi.fn(),
  stopSharingRoute: vi.fn<(owner: string) => Promise<void>>(),
  disconnectRoute: vi.fn<(owner: string) => Promise<void>>(),
  shareRoute:
    vi.fn<(owner: string, focus: string, selection: RouteShareSelection) => Promise<void>>(),
  requestRouteControl: vi.fn<(owner: string, focus: string, revision: string) => Promise<void>>(),
  stopRouteControl: vi.fn<(owner: string, focus: string, revision: string) => Promise<void>>(),
  setRouteKeyboard:
    vi.fn<(owner: string, focus: string, visible: boolean, revision: string) => Promise<void>>(),
  setRouteInputMode:
    vi.fn<(owner: string, focus: string, mode: string, revision: string) => Promise<void>>(),
  sendRouteKey:
    vi.fn<
      (
        owner: string,
        focus: string,
        hidUsage: number,
        modifiers: number,
        revision: string,
      ) => Promise<void>
    >(),
  requestWindowChoices: vi.fn<(options?: { page?: number }) => Promise<WindowOffer>>(),
  getHostSettings: vi.fn<() => Promise<HostSettings>>(),
  changeQuality: vi.fn<(bitrate: number | null) => Promise<QualityChange>>(),
  changeQualityField:
    vi.fn<
      (field: "maxFPS" | "bitrate" | "captureScale", value: number | null) => Promise<QualityChange>
    >(),
  connectRoute: vi.fn<() => Promise<void>>(),
  addListener: vi.fn(),
}));

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
  longPresses: new WeakMap<HTMLButtonElement, () => void>(),
  accessibilityAction: new WeakMap<HTMLButtonElement, (actionName: string) => void>(),
  confirm: vi.fn(),
  dismiss: vi.fn<(onClose: () => void) => void>(),
  focus: vi.fn(),
  announce: vi.fn(),
  measure: vi.fn<(callback: (x: number, y: number, w: number, h: number) => void) => void>(),
  viewport: null as ((viewport: Viewport) => void) | null,
  capsule: { onHeight: null as ((height: number) => void) | null },
}));

let live = false;
let owner = "fixture-owner";
let connectCalls = 0;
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
vi.mock("expo", () => {
  // One stable DOM ref per stage ref: an inline ref would detach/attach every
  // commit and the zoom handle would remount in a loop.
  const attached = new WeakMap<object, (node: unknown) => void>();
  return {
    Platform: { OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios" },
    requireNativeView:
      () =>
      (props: {
        accessibilityLabel?: string;
        onViewportChange?: (event: { nativeEvent: Viewport }) => void;
        ref?: RefObject<unknown> | ((node: unknown) => void);
      }) => {
        captured.viewport = props.onViewportChange
          ? (viewport) => props.onViewportChange!({ nativeEvent: viewport })
          : null;
        const ref = props.ref;
        let setRef: ((node: unknown) => void) | undefined;
        if (ref) {
          setRef = attached.get(ref);
          if (!setRef) {
            setRef = (node) => {
              // The command handle is what the module's imperative ref calls.
              const handle = node && {
                fit: native.fit,
                fill: native.fill,
                zoomBy: native.zoomBy,
              };
              if (typeof ref === "function") ref(handle);
              else (ref as RefObject<unknown>).current = handle;
            };
            attached.set(ref, setRef);
          }
        }
        return <div role="img" aria-label={props.accessibilityLabel} ref={setRef} />;
      },
    requireOptionalNativeModule: () => ({
      ...native,
      prepareHomeRoute: async () => owner,
      releaseRoute: async () => {},
      beginRouteFocus: () => "fixture-focus",
    }),
  };
});

vi.mock("react-native", () => {
  const View = ({
    children,
    style,
    accessibilityRole,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    style?: unknown;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      style={domStyles.toDom(style) as CSSProperties | undefined}
    >
      {children}
    </div>
  );
  // The stage's floating controls wrapper: the one rect the mounted checks read.
  const AnimatedView = ({ children, style }: { children?: ReactNode; style?: unknown }) => (
    <div data-animated-view style={domStyles.toDom(style) as CSSProperties | undefined}>
      {children}
    </div>
  );
  return {
    View,
    Animated: { View: AnimatedView },
    ScrollView: ({
      children,
      ref,
      style,
    }: {
      children: ReactNode;
      ref?: RefObject<unknown>;
      style?: unknown;
    }) => (
      <div
        style={domStyles.toDom(style) as CSSProperties | undefined}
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
      // Reduce motion is known off here, so zoom commands animate; the lane's
      // own tests pin the unknown default separately.
      isReduceMotionEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: captured.focus,
      announceForAccessibility: captured.announce,
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: { addEventListener: () => ({ remove() {} }) },
    useWindowDimensions: () => ({ ...environment.window, fontScale: 1 }),
    Pressable: ({
      accessibilityActions,
      accessibilityHint,
      accessibilityLabel,
      accessibilityRole,
      accessibilityState,
      ref,
      children,
      disabled,
      onAccessibilityAction,
      onPress,
      onLongPress,
      style,
      testID,
    }: {
      accessibilityActions?: readonly { name: string; label?: string }[];
      accessibilityHint?: string;
      accessibilityLabel?: string;
      accessibilityRole?: string;
      accessibilityState?: {
        checked?: boolean | "mixed";
        disabled?: boolean;
        expanded?: boolean;
        selected?: boolean;
      };
      ref?: RefObject<unknown>;
      children?: ReactNode | (() => ReactNode);
      disabled?: boolean;
      onAccessibilityAction?: (event: { nativeEvent: { actionName: string } }) => void;
      onPress?: () => void;
      onLongPress?: () => void;
      style?: unknown;
      testID?: string;
    }) => (
      <button
        data-testid={testID}
        data-accessibility-actions={
          accessibilityActions ? JSON.stringify(accessibilityActions) : undefined
        }
        style={domStyles.toDom(style) as CSSProperties | undefined}
        ref={(node) => {
          if (ref) ref.current = node && { measureInWindow: captured.measure };
          if (node && onPress) captured.presses.set(node, onPress);
          if (node && onLongPress) captured.longPresses.set(node, onLongPress);
          if (node && onAccessibilityAction)
            captured.accessibilityAction.set(node, (actionName) =>
              onAccessibilityAction({ nativeEvent: { actionName } }),
            );
        }}
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        aria-description={accessibilityHint}
        aria-selected={accessibilityState?.selected}
        aria-checked={accessibilityState?.checked}
        aria-disabled={accessibilityState?.disabled}
        aria-expanded={accessibilityState?.expanded}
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
vi.mock("expo-constants", () => ({ default: { expoConfig: { version: "0.7.0" } } }));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => environment.insets,
}));
const keyboard = vi.hoisted(() => ({ visible: false, height: 0 }));
vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: { isVisible: boolean; height: number }) => unknown) =>
    select({ isVisible: keyboard.visible, height: keyboard.height }),
}));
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
vi.mock("../../components/ui/Dialog", () => ({ confirm: captured.confirm }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    role,
    accessibilityLabel,
  }: {
    children: ReactNode;
    style?: unknown;
    role?: string;
    accessibilityLabel?: string;
  }) => (
    <div
      role={role}
      aria-label={accessibilityLabel}
      style={domStyles.toDom(style) as CSSProperties | undefined}
    >
      {children}
    </div>
  ),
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
vi.mock("./useMirrorKeyboard", () => ({
  useMirrorKeyboard: () => ({
    height: keyboard.visible ? keyboard.height : 0,
    lift: environment.keyboardLift,
    reservedHeight: environment.keyboardReserved ?? (keyboard.visible ? keyboard.height : 0),
  }),
}));
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => environment.posture }));
vi.mock("./MirrorControlCapsule", async () => {
  const actual =
    await vi.importActual<typeof import("./MirrorControlCapsule")>("./MirrorControlCapsule");
  return {
    MIRROR_CAPSULE_HEIGHT: actual.MIRROR_CAPSULE_HEIGHT,
    MIRROR_CAPSULE_IDLE_MS: actual.MIRROR_CAPSULE_IDLE_MS,
    MIRROR_DOCKED_TOP_PAD: actual.MIRROR_DOCKED_TOP_PAD,
    MirrorControlCapsule: (props: ComponentProps<typeof actual.MirrorControlCapsule>) => {
      captured.capsule.onHeight = props.onHeight ?? null;
      // One test mounts the real capsule: the stand-in is a shortcut, not a
      // different contract.
      if (environment.realCapsule) return <actual.MirrorControlCapsule {...props} />;
      return (
        <div role="toolbar" aria-label="Mirror controls">
          <button aria-label="Open display options" onClick={props.onOpenDisplay}>
            {props.displayName}
          </button>
          {props.keyboard ? (
            <button
              role="switch"
              aria-label={props.keyboard.checked ? "Hide keyboard" : "Show keyboard"}
              disabled={props.keyboard.disabled}
              onClick={props.keyboard.onToggle}
            />
          ) : null}
          {props.inputMode ? (
            <button
              role="switch"
              aria-label="Input mode"
              aria-valuetext={props.inputMode.mode === "touchpad" ? "Touchpad" : "Direct Touch"}
              aria-checked={props.inputMode.mode === "touchpad"}
              disabled={props.inputMode.disabled}
              onClick={() => props.inputMode?.onSelect("touchpad")}
            />
          ) : null}
          {props.zoomSlot}
          <button
            aria-label="Disconnect"
            disabled={props.disconnecting}
            onClick={() => void props.disconnect(props.captureToken())}
          />
        </div>
      );
    },
    MirrorControlHandle: ({ onShow }: { onShow: () => void }) => (
      <button aria-label="Show controls" onClick={onShow} />
    ),
  };
});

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

type PopoverEnvironment = {
  window?: { width: number; height: number };
  insets?: { top: number; bottom: number; left: number; right: number };
  posture?: (typeof environment)["posture"];
  /** The gesture lane's trackpad deck rect; absent mounts no deck. */
  inputDeck?: MirrorRect;
  /**
   * Whether the helper presses the Display chip after mount (the default).
   * A pane with no room for a chip draws only the handle, so there is
   * nothing to press there.
   */
  openDisplay?: boolean;
  /** Initial `getConnectionState` answer; the live session when omitted. */
  connection?: unknown;
  /** Rejection for `connectRoute`, e.g. a superseded native refusal. */
  connectError?: unknown;
  /** Called when the route asks to close, e.g. the recovery panel's Cancel. */
  onClose?: () => void;
};

async function openPopover(options: PopoverEnvironment = {}) {
  vi.resetAllMocks();
  live = false;
  connectCalls = 0;
  owner = "fixture-owner";
  captured.viewport = null;
  captured.capsule.onHeight = null;
  environment.realCapsule = false;
  environment.keyboardLift = 0;
  environment.keyboardReserved = null;
  environment.window = options.window ?? { width: 390, height: 844 };
  environment.insets = options.insets ?? { top: 0, left: 0, right: 0, bottom: 0 };
  environment.inputDeck = options.inputDeck ?? null;
  environment.posture = options.posture ?? null;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  native.getConnectionState.mockImplementation(async () =>
    options.connection !== undefined ? options.connection : live ? connected() : { phase: "idle" },
  );
  native.connectRoute.mockImplementation(async () => {
    connectCalls += 1;
    if (options.connectError !== undefined) throw options.connectError;
    live = true;
    emitNative("onConnectionStateChanged", connected());
    emitNative("onSourcesChanged", await native.getSources());
  });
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
    field: "bitrate",
    requested: bitrate,
    applied: true,
    settings: hostSettingsState(bitrate ?? 15_000_000, { pinnedBitrate: bitrate }),
  }));
  native.changeQualityField.mockImplementation(async (field, value) => {
    const base = hostSettingsState(15_000_000);
    if (field === "maxFPS") {
      const maxFPS = value ?? base.maxFPS;
      return {
        field,
        requested: value,
        applied: true,
        settings: { ...base, maxFPS, pinnedMaxFPS: value },
      };
    }
    if (field === "captureScale") {
      const captureScale = value ?? base.captureScale;
      return {
        field,
        requested: value,
        applied: true,
        settings: { ...base, captureScale, pinnedCaptureScale: value },
      };
    }
    const bitrate = value ?? base.bitrate;
    return {
      field,
      requested: value,
      applied: true,
      settings: { ...base, bitrate, pinnedBitrate: value },
    };
  });
  native.stopSharingRoute.mockResolvedValue(undefined);
  native.disconnectRoute.mockResolvedValue(undefined);
  native.shareRoute.mockResolvedValue(undefined);
  native.sendRouteKey.mockResolvedValue(undefined);
  native.requestWindowChoices.mockResolvedValue(offeredWindow);
  const container = document.createElement("div");
  const root = createRoot(container);
  // Stable prop identities: a rerender must not resubscribe the native session.
  const isRouteActive = () => true;
  const routeInactive: { retire: (() => void) | null } = { retire: null };
  const subscribeToRouteInactive = (retire: () => void) => {
    routeInactive.retire = retire;
    return () => {
      routeInactive.retire = null;
    };
  };
  const onClose = options.onClose ?? (() => {});
  // A fresh element every time: the mocks read the mutable environment at render.
  const stage = () => (
    <MirrorStage
      macId="fixture-mac"
      revision="fixture-revision"
      active={environment.active}
      foreground={environment.foreground}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={onClose}
      inputDeck={environment.inputDeck}
    />
  );
  await act(async () => root.render(stage()));
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const press = (label: string) => act(async () => button(label)!.click());
  const longPress = (label: string) =>
    act(async () => {
      const handler = button(label) ? captured.longPresses.get(button(label)!) : undefined;
      if (!handler) throw new Error(`No long press on ${label}`);
      handler();
    });
  const actions = (label: string) => {
    const node = button(label);
    return node?.dataset.accessibilityActions
      ? (JSON.parse(node.dataset.accessibilityActions) as { name: string; label?: string }[])
      : [];
  };
  const accessibilityAction = (label: string, actionName: string) =>
    act(async () => {
      const handler = button(label) ? captured.accessibilityAction.get(button(label)!) : undefined;
      if (!handler) throw new Error(`No accessibility action on ${label}`);
      handler(actionName);
    });
  if (options.openDisplay !== false) await press("Open display options");
  return {
    button,
    press,
    longPress,
    actions,
    accessibilityAction,
    async rerender() {
      await act(async () => root.render(stage()));
    },
    /** The route loses focus: the same blur a navigation or backgrounding fires. */
    async blur() {
      await act(async () => routeInactive.retire?.());
    },
    controls: () => container.querySelector<HTMLElement>("[data-animated-view]"),
    card: () => container.querySelector<HTMLElement>('[aria-label="Display options"]'),
    emit: (sources: Sources) => emit(sources),
    share: (state: ShareState) => share(state),
    emitHostSettings: (settings: HostSettings) => hostSettings(settings),
    emitViewport(viewport: Viewport) {
      captured.viewport?.(viewport);
    },
    toolbars: () => [...container.querySelectorAll<HTMLElement>('[role="toolbar"]')],
    async closeConnection(reason: CloseReason, macId = "fixture-mac") {
      if (macId === "fixture-mac") live = false;
      await act(async () =>
        emitNative("onConnectionStateChanged", {
          phase: "closed",
          reason,
          macId,
          willRetry: false,
        }),
      );
    },
    retryConnection(nextOwner: string) {
      owner = nextOwner;
      return press("Retry");
    },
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
    // The Display card is also a dialog; the chooser sheet is the <section>.
    sheet: () => container.querySelector('section[role="dialog"]'),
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

it("hides the old Mirror surface at lock and reconnects only on an explicit retry", async () => {
  await using ui = await openPopover();
  const oldPicture: ShareState = {
    phase: "sharing",
    target: "screen",
    picture: { width: 1440, height: 900 },
  };
  await act(async () => ui.share(oldPicture));
  expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
  await ui.closeConnection("macLocked");
  expect(ui.container.textContent).toContain("The Mac is locked");
  expect(ui.container.textContent).toContain("Unlock the Mac, then try again.");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(ui.toolbars()).toHaveLength(0);

  // A stale drawable or offered catalog is not an unlock confirmation.
  await act(async () => {
    ui.share(oldPicture);
    ui.emit(available);
  });
  expect(ui.container.textContent).toContain("The Mac is locked");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(native.requestRouteControl).not.toHaveBeenCalled();

  await ui.retryConnection("explicit-fresh-owner");
  expect(ui.container.textContent).not.toContain("The Mac is locked");
  expect(ui.button("Open display options")).not.toBeNull();
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("distinguishes off-console and lets Cancel exit without reconnecting or requesting access", async () => {
  const onClose = vi.fn();
  await using ui = await openPopover({ onClose });
  await ui.closeConnection("macSessionUnavailable");
  expect(ui.container.textContent).toContain("The Mac isn’t signed in");
  expect(ui.container.textContent).toContain("Sign in to your account on the Mac");
  expect(ui.container.textContent).not.toContain("The Mac is locked");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  await ui.press("Cancel");
  expect(onClose).toHaveBeenCalledOnce();
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(native.requestRouteControl).not.toHaveBeenCalled();
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
  expect(native.disconnectRoute).not.toHaveBeenCalled();
});

it("names an older Mac host from the sources payload instead of the generic line", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit({ ...available, hostVersion: "0.6.2" }));
  expect(ui.container.textContent).toContain("Relaunch AppShare on your Mac");
  expect(ui.container.textContent).toContain(
    "Your Mac runs AppShare 0.6.2, older than 0.7 on this device.",
  );
  expect(ui.container.textContent).not.toContain("Waiting for the Mac to share…");
});

it("keeps the generic line for a current Mac host", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit({ ...available, hostVersion: "0.7.0" }));
  expect(ui.container.textContent).not.toContain("Relaunch AppShare on your Mac");
  expect(ui.container.textContent).toContain("Waiting for the Mac to share…");
});

it("keeps the generic line for a malformed host version", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit({ ...available, hostVersion: "not-a-version" }));
  expect(ui.container.textContent).not.toContain("Relaunch AppShare on your Mac");
  expect(ui.container.textContent).toContain("Waiting for the Mac to share…");
});

it("does not replace this route with another Mac's late close", async () => {
  await using ui = await openPopover();
  await ui.closeConnection("macLocked", "another-mac");
  expect(ui.container.textContent).not.toContain("The Mac is locked");
  expect(ui.button("Open display options")).not.toBeNull();
});

it("still retires the picture for a generic close from an old bridge without a Mac id", async () => {
  await using ui = await openPopover();
  await act(async () =>
    ui.share({ phase: "sharing", target: "screen", picture: { width: 1440, height: 900 } }),
  );
  expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
  live = false;
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "closed",
      reason: "timeout",
      willRetry: false,
    }),
  );
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(ui.toolbars()).toHaveLength(0);
  expect(ui.button("Back")).not.toBeNull();
  expect(ui.container.textContent).not.toContain("The Mac is locked");
});

it("shows a native reconnect attempt without starting a retry of its own", async () => {
  await using ui = await openPopover();
  expect(connectCalls).toBe(1);
  // The retry belongs to native; its event may carry no owner at all.
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "reconnecting",
      macId: "fixture-mac",
      attempt: 2,
    }),
  );
  expect(ui.container.textContent).toContain("Reconnecting… (attempt 2)");
  expect(ui.container.textContent).not.toContain("The Mac is busy.");
  // No manual Retry while native owns the retry, and no second connect.
  expect(ui.button("Retry")).toBeNull();
  expect(connectCalls).toBe(1);
});

it("adopts an ownerless native retry instead of opening a competing connection", async () => {
  await using ui = await openPopover({
    openDisplay: false,
    connection: { phase: "reconnecting", macId: "fixture-mac", attempt: 2 },
    connectError: { code: "superseded", message: "A newer connection took its place." },
  });
  expect(ui.container.textContent).toContain("Reconnecting… (attempt 2)");
  expect(ui.container.textContent).not.toContain("A newer connection took its place.");
  expect(connectCalls).toBe(0);
});

it("shows a retrying close as reconnecting rather than a terminal reason", async () => {
  await using ui = await openPopover();
  // A held locked publication is a waiting cause; a native retry owns the
  // line and must not be renamed by it.
  await act(async () => ui.emit({ ...available, unavailable: "macLocked" }));
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "closed",
      macId: "fixture-mac",
      reason: "networkLost",
      willRetry: true,
    }),
  );
  expect(ui.container.textContent).toContain("Reconnecting…");
  expect(ui.container.textContent).not.toContain("Can’t reach this Mac");
  expect(ui.container.textContent).not.toContain("The Mac is locked");
  expect(ui.container.textContent).not.toContain("Lost the connection to the Mac.");
  expect(ui.button("Retry")).toBeNull();
});

it("keeps a terminal close terminal: one manual Retry, no retry claim", async () => {
  await using ui = await openPopover();
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "closed",
      macId: "fixture-mac",
      reason: "networkLost",
      willRetry: false,
    }),
  );
  expect(ui.container.textContent).toContain("Can’t reach this Mac");
  expect(ui.container.textContent).not.toContain("Reconnecting");
  expect(ui.button("Retry")).not.toBeNull();
});

it("treats an old bridge without a retry fact as a plain close", async () => {
  await using ui = await openPopover();
  // An old host knows no willRetry field and never emits reconnecting.
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "closed",
      macId: "fixture-mac",
      reason: "timeout",
    }),
  );
  expect(ui.container.textContent).toContain("Can’t reach this Mac");
  expect(ui.container.textContent).not.toContain("Reconnecting");
  expect(ui.button("Retry")).not.toBeNull();
});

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
): Extract<HostSettings, { supported: true }> => ({
  supported: true,
  bitrate,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: bitrate / 1_000_000 },
  away: null,
  pinnedBitrate: null,
  pendingBitrate: null,
  presets: [4_000_000, 8_000_000, 15_000_000, 25_000_000, 40_000_000, 80_000_000, 150_000_000],
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  maxFPSChoices: [60, 120],
  captureScaleChoices: [2, 1],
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

it("keeps the key row off a live window share even with an armed control grant", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  await act(async () => {
    ui.emit(pending);
    ui.share({ phase: "starting", target: "window" });
  });
  await act(async () => ui.emit(choiceOffer));
  await ui.press("Fixture, Draft");
  native.getShareState.mockResolvedValue(approved);
  await act(async () => frame.resolve());
  // The Mac reports an armed lease on the window share: control is active.
  const windowControl: Sources = {
    screen: {
      offered: false,
      canControl: false,
      displays: [],
      controlState: "active",
      controlRevision: "22222222-2222-4222-8222-222222222222",
      controlKeyboard: false,
    },
    window: { offered: false },
    siblings: [],
  };
  await act(async () => ui.emit(windowControl));
  await ui.press("Open display options");
  // A window is single-window input: no key row, unlike a whole-display grant.
  expect(ui.button("Escape key")).toBeNull();
  expect(ui.button("Return key")).toBeNull();
  expect(native.sendRouteKey).not.toHaveBeenCalled();
});

it("keeps the native picture mounted through a foreground interruption", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  const picture = () => ui.container.querySelector('[role="img"]');
  expect(picture()).not.toBeNull();
  try {
    // Notification panel / app-switcher preview: no chrome may act, but the
    // view that owns the selected mode and zoom must not be re-bound.
    environment.active = false;
    environment.foreground = true;
    await ui.rerender();
    expect(picture()).not.toBeNull();

    environment.active = true;
    await ui.rerender();
    expect(picture()).not.toBeNull();

    // A real background still ends the share and unmounts the view.
    environment.active = false;
    environment.foreground = false;
    await ui.rerender();
    expect(picture()).toBeNull();
  } finally {
    environment.active = true;
    environment.foreground = true;
  }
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
  expect(ui.container.textContent).toContain("No window to share");
  expect(ui.container.textContent).toContain("The Mac isn’t offering a window right now.");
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
  // The base reading: this picture is based on the cover (Fill).
  isCover: true,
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

it("yields Keyboard and the one zoom switch to the Display card and tucks them together", async () => {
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

    // Active control: one capsule toolbar carries Keyboard and the Fit/Fill switch.
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.button("Fit screen")).not.toBeNull();
    expect(ui.button("Fill")).not.toBeNull();
    // Exactly one option is selected: this viewport is at cover.
    expect(ui.button("Fill")?.getAttribute("aria-checked")).toBe("true");
    expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("false");

    // Open Display: its card takes the slot and retires Keyboard and the switch.
    await ui.press("Open display options");
    expect(ui.button("Close display options")).not.toBeNull();
    expect(ui.button("Studio, selected")).not.toBeNull();
    expect(ui.button("Show keyboard")).toBeNull();
    expect(ui.button("Fit screen")).toBeNull();
    expect(ui.button("Fill")).toBeNull();

    // Close it: both controls return to the capsule, once each.
    await ui.press("Close display options");
    expect(ui.button("Close display options")).toBeNull();
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.container.querySelectorAll('[aria-label="Fit screen"]')).toHaveLength(1);
    expect(ui.container.querySelectorAll('[aria-label="Fill"]')).toHaveLength(1);

    // Idle: the capsule tucks to the grip, taking Keyboard and the switch with it.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.toolbars()).toHaveLength(0);
    expect(ui.button("Show keyboard")).toBeNull();
    expect(ui.button("Fit screen")).toBeNull();

    // The grip brings the whole capsule back together.
    await ui.press("Show controls");
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.button("Fit screen")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps the Display control reachable while typing after the idle timeout and a blur", async () => {
  // Timers before mount: the tuck deadline is scheduled under the fake clock.
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    // The real capsule, without the Display card in its slot.
    await ui.press("Close display options");
    expect(ui.card()).toBeNull();
    await act(async () => vi.advanceTimersByTime(5_000));
    // The keyboard hold outranks the idle tuck: the Hide control stays.
    expect(ui.button("Open display options")).not.toBeNull();
    await ui.blur();
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Open display options")).not.toBeNull();
    // The bottom rail rides the IME: the drawn origin is its keyboard-free
    // base and the lift is what the person sees (insets.bottom is 0 here).
    environment.keyboardLift = -300;
    await ui.rerender();
    const controls = ui.controls()!;
    const ride = Number.parseFloat(
      /translateY\((-?[\d.]+)px\)/.exec(controls.style.transform)?.[1] ?? "0",
    );
    expect(
      Number.parseFloat(controls.style.top) + ride + Number.parseFloat(controls.style.maxHeight),
    ).toBeLessThanOrEqual(844 - 300);
  } finally {
    environment.screenReader = true;
    environment.keyboardLift = 0;
    keyboard.visible = false;
    keyboard.height = 0;
    vi.useRealTimers();
  }
});

it("keeps the Duo picture on the far screen from the right rail", async () => {
  await using ui = await openPopover({
    window: { width: 900, height: 1350 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 446, y: 0, width: 8, height: 1350 },
    },
  });
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitViewport(viewport));
  const controls = ui.controls()!;
  const picture = ui.container.querySelector('[role="img"]')!.parentElement!;
  const controlsRect = {
    x: Number.parseFloat(controls.style.left || "0"),
    y: Number.parseFloat(controls.style.top || "0"),
    width: Number.parseFloat(controls.style.width || "0"),
    height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
  };
  const pictureRect = {
    x: Number.parseFloat(picture.style.left || "0"),
    y: Number.parseFloat(picture.style.top || "0"),
    width: Number.parseFloat(picture.style.width || "0"),
    height: Number.parseFloat(picture.style.height || "0"),
  };
  // The rail is the right screen's column under the pill (32 + 8).
  expect(controlsRect).toEqual({ x: 744, y: 72, width: 148, height: 56 });
  expect(controlsRect.x).toBeGreaterThanOrEqual(454);
  // The picture keeps the far screen: no overlap with the rail.
  expect(pictureRect.x + pictureRect.width).toBeLessThanOrEqual(controlsRect.x);
  expect(overlaps(pictureRect, controlsRect)).toBe(false);
  expect(pictureRect.width).toBeGreaterThan(0);
  expect(pictureRect.height).toBeGreaterThan(0);
});

it("keeps the book rail on the right screen and the Display card on its side", async () => {
  // A realistic Fold book: 673 wide, the crease at 336-343, 32/20 insets.
  await using ui = await openPopover({
    window: { width: 673, height: 841 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
  });
  environment.posture = {
    orientation: "vertical",
    bent: true,
    rect: { x: 336, y: 0, width: 8, height: 841 },
  };
  await ui.rerender();
  const controls = ui.controls();
  const card = ui.card();
  expect(controls).not.toBeNull();
  expect(card).not.toBeNull();
  const controlsRect = {
    x: Number.parseFloat(controls!.style.left || "0"),
    y: Number.parseFloat(controls!.style.top || "0"),
    width: Number.parseFloat(controls!.style.width || "0"),
    height: Number.parseFloat(controls!.style.maxHeight || controls!.style.height || "0"),
  };
  // The rail hugs the right screen's edge, under the pill row (32 + 8).
  expect(controlsRect).toEqual({ x: 517, y: 72, width: 148, height: 56 });
  expect(controlsRect.x).toBeGreaterThanOrEqual(343);
  // The card is the surface that still respects the fold: it stays inside the
  // layout's chosen side, so the crease is never crossed.
  const x = Number.parseFloat(card!.style.left || "0");
  const width = Number.parseFloat(card!.style.width || "0");
  expect(width).toBeGreaterThan(0);
  expect(x + width <= 336).toBe(true);
});

it("anchors the mounted Display card to the visible IME rail, not its origin", async () => {
  keyboard.visible = true;
  keyboard.height = 200;
  try {
    await using ui = await openPopover({
      window: { width: 393, height: 852 },
      insets: { top: 0, bottom: 34, left: 0, right: 0 },
    });
    // The picture slot mounts only while sharing; its 900x600 picture leaves
    // the bottom letterbox band free, so the rail settles there.
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await act(async () => ui.share(sharing));
    // The real lift is -(keyboard - safe bottom): the drawn rail settles at y584.
    environment.keyboardLift = -(200 - 34);
    await act(async () => ui.emitViewport({ ...viewport, zoom: 1, isFit: true }));
    // The share may have closed the card; reopen only if it did.
    if (ui.card() === null) await ui.press("Open display options");
    const controls = ui.controls()!;
    const origin = {
      x: Number.parseFloat(controls.style.left),
      y: Number.parseFloat(controls.style.top),
      width: Number.parseFloat(controls.style.width),
      height: Number.parseFloat(controls.style.maxHeight),
    };
    const ride = Number.parseFloat(
      /translateY\((-?[\d.]+)px\)/.exec(controls.style.transform)?.[1] ?? "0",
    );
    const visibleRail = { ...origin, y: origin.y + ride };
    // The drawn origin is the keyboard-free base (y750); the person sees y584.
    expect(origin.y).toBe(750);
    expect(visibleRail).toEqual({ x: 16.5, y: 584, width: 360, height: 56 });
    const card = ui.card();
    expect(card).not.toBeNull();
    const cardRect = {
      x: Number.parseFloat(card!.style.left),
      y: 852 - Number.parseFloat(card!.style.bottom) - Number.parseFloat(card!.style.maxHeight),
      width: Number.parseFloat(card!.style.width),
      height: Number.parseFloat(card!.style.maxHeight),
    };
    expect(overlaps(cardRect, visibleRail)).toBe(false);
    expect(cardRect.y + cardRect.height).toBeLessThanOrEqual(852 - 200);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps an accessible Show controls handle when no card or sheet can open", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    // 200x200 is narrower than the card and sheet minimums: the slot is null.
    await using ui = await openPopover({ window: { width: 200, height: 200 } });
    await ui.press("Open display options");
    expect(ui.card()).toBeNull();
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();
    const controls = ui.controls()!;
    const rect = {
      x: Number.parseFloat(controls.style.left || "0"),
      y: Number.parseFloat(controls.style.top || "0"),
      width: Number.parseFloat(controls.style.width || "0"),
      height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
    };
    // Reachable: the handle column stays inside the window.
    expect(rect.x).toBeGreaterThanOrEqual(0);
    expect(rect.y).toBeGreaterThanOrEqual(0);
    expect(rect.x + rect.width).toBeLessThanOrEqual(200);
    expect(rect.y + rect.height).toBeLessThanOrEqual(200);
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps the handle in a compact landscape pane where the IME leaves no chip of column", async () => {
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    // 844x390, safe bottom 20, IME 335: the keyboard top is y55 and the tuck
    // handle is y8-56, so the revealed column above it is zero high. Safe
    // top 0 puts the tuck handle at y8-56 with no column above it. No chip
    // fits - the Keyboard/Hide chip is absent by measurement, and the 48x48
    // handle is the accessible fallback instead of a zero-height surface.
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 844, height: 390 },
      insets: { top: 0, bottom: 20, left: 0, right: 0 },
    });
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.button("Show keyboard")).toBeNull();
    const controls = ui.controls();
    expect(controls).not.toBeNull();
    const rect = {
      x: Number.parseFloat(controls!.style.left || "0"),
      y: Number.parseFloat(controls!.style.top || "0"),
      width: Number.parseFloat(controls!.style.width || "0"),
      height: Number.parseFloat(controls!.style.maxHeight || controls!.style.height || "0"),
    };
    // The real handle, not a zero-height column, inside the window.
    expect(rect).toEqual({ x: 792, y: 8, width: 44, height: 44 });
    expect(rect.x + rect.width).toBeLessThanOrEqual(844);
    expect(rect.y + rect.height).toBeLessThanOrEqual(390);
    // Pressing the handle reveals no surface: the strip still holds no chip.
    await ui.press("Show controls");
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.button("Open display options")).toBeNull();
    // No card or scrim opens over nothing: no trigger, no zero-height card.
    expect(ui.card()).toBeNull();
    expect(ui.button("Close display options")).toBeNull();
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("long-presses the tucked handle into the exit surface and never on a plain tap", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({ openDisplay: false });
    // Idle: the capsule tucks to the named handle.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.toolbars()).toHaveLength(0);

    // A plain tap restores the rail and opens nothing.
    await ui.press("Show controls");
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Back")).toBeNull();

    // Tuck again, then long-press: the compact exit surface is presented.
    await act(async () => vi.advanceTimersByTime(5_000));
    await ui.longPress("Show controls");
    expect(ui.button("Back")).not.toBeNull();
    expect(ui.button("Disconnect")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("exposes the tucked handle's More actions accessibility action into the same exit surface", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({ openDisplay: false });
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();

    // The handle names the action assistive users can invoke; an action it
    // does not own is ignored.
    expect(ui.actions("Show controls")).toEqual([{ name: "longpress", label: "More actions" }]);
    await ui.accessibilityAction("Show controls", "activate");
    expect(ui.button("Back")).toBeNull();

    // Invoking longpress is the long-press path: the exit surface opens with
    // Disconnect and Back.
    await ui.accessibilityAction("Show controls", "longpress");
    expect(ui.button("Back")).not.toBeNull();
    expect(ui.button("Disconnect")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("moves focus to Disconnect when the exit surface opens", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  const originalFrame = globalThis.requestAnimationFrame;
  vi.stubGlobal("requestAnimationFrame", frame);
  try {
    await using ui = await openPopover({ openDisplay: false });
    await act(async () => vi.advanceTimersByTime(5_000));
    await ui.longPress("Show controls");
    // The handle that was focused is gone: focus is scheduled onto the first
    // action, not left on the picture.
    expect(captured.focus).not.toHaveBeenCalled();
    const moveFocus = frame.mock.lastCall![0];
    await act(async () => moveFocus(0));
    expect(captured.focus).toHaveBeenCalledExactlyOnceWith(42);
  } finally {
    vi.stubGlobal("requestAnimationFrame", originalFrame);
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps Disconnect and Back on the exit surface where no capsule fits", async () => {
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 844, height: 390 },
      insets: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    // The 55 pt strip above the IME leaves no room for one chip: the handle
    // is the whole capsule, and the long press is the only exit.
    expect(ui.button("Show controls")).not.toBeNull();
    await ui.longPress("Show controls");
    const surface = ui.container.querySelector<HTMLElement>('[role="menu"]');
    expect(surface).not.toBeNull();
    expect(ui.button("Disconnect")).not.toBeNull();
    expect(ui.button("Back")).not.toBeNull();
    // The surface stays inside the strip the person can actually see.
    const y = Number.parseFloat(surface!.style.top);
    const surfaceHeight = Number.parseFloat(surface!.style.height);
    expect(y).toBeGreaterThanOrEqual(0);
    expect(y + surfaceHeight).toBeLessThanOrEqual(390 - 335);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps the Disconnect confirmation on the exit surface and tears down only on confirm", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  const onClose = vi.fn();
  try {
    await using ui = await openPopover({ openDisplay: false, onClose });
    await act(async () => vi.advanceTimersByTime(5_000));
    await ui.longPress("Show controls");
    await ui.press("Disconnect");

    expect(captured.confirm).toHaveBeenCalledOnce();
    const request = captured.confirm.mock.lastCall![0];
    expect(request).toMatchObject({
      title: "Disconnect from this Mac?",
      confirmText: "Disconnect",
      destructive: true,
    });
    // Opening the confirmation ends nothing by itself.
    expect(native.stopSharingRoute).not.toHaveBeenCalled();
    expect(native.disconnectRoute).not.toHaveBeenCalled();
    expect(onClose).not.toHaveBeenCalled();

    await act(async () => request.onConfirm());
    expect(native.stopSharingRoute).toHaveBeenCalledWith("fixture-owner");
    expect(native.disconnectRoute).toHaveBeenCalledWith("fixture-owner");
    expect(onClose).toHaveBeenCalledOnce();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps Disconnect reachable from the action-opened exit and behind its confirmation", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  const onClose = vi.fn();
  try {
    await using ui = await openPopover({ openDisplay: false, onClose });
    await act(async () => vi.advanceTimersByTime(5_000));
    await ui.accessibilityAction("Show controls", "longpress");

    // Reachable and enabled: the action path draws the same row.
    expect(ui.button("Disconnect")?.disabled).toBe(false);
    await ui.press("Disconnect");
    expect(captured.confirm).toHaveBeenCalledOnce();
    const request = captured.confirm.mock.lastCall![0];
    expect(request).toMatchObject({
      title: "Disconnect from this Mac?",
      confirmText: "Disconnect",
      destructive: true,
    });
    // Asking ends nothing by itself.
    expect(native.stopSharingRoute).not.toHaveBeenCalled();
    expect(native.disconnectRoute).not.toHaveBeenCalled();
    expect(onClose).not.toHaveBeenCalled();

    await act(async () => request.onConfirm());
    expect(native.stopSharingRoute).toHaveBeenCalledWith("fixture-owner");
    expect(native.disconnectRoute).toHaveBeenCalledWith("fixture-owner");
    expect(onClose).toHaveBeenCalledOnce();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("backs out of the exit surface without ending the share", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({ openDisplay: false });
    await act(async () => vi.advanceTimersByTime(5_000));
    await ui.longPress("Show controls");
    await ui.press("Back");
    // Back returns to the mirror: no confirmation, no teardown.
    expect(ui.button("Back")).toBeNull();
    expect(captured.confirm).not.toHaveBeenCalled();
    expect(native.stopSharingRoute).not.toHaveBeenCalled();
    expect(native.disconnectRoute).not.toHaveBeenCalled();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("dismisses the exit surface on a tap outside its row and keeps the share", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover();
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await ui.press("Close display options");
    await act(async () => ui.share(sharing));
    await act(async () => ui.emitViewport(viewport));
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();

    await ui.longPress("Show controls");
    const menu = ui.container.querySelector<HTMLElement>('[role="menu"]')!;
    // The menu hugs its row instead of covering the strip: the scrim owns
    // every tap outside the two buttons.
    expect(Number.parseFloat(menu.style.width)).toBeLessThan(environment.window.width);
    expect(Number.parseFloat(menu.style.height)).toBe(56);

    await act(async () =>
      ui.container.querySelector<HTMLButtonElement>('[data-testid="mirror-exit-scrim"]')!.click(),
    );
    expect(ui.button("Back")).toBeNull();
    // Only the surface closed: the share is still mounted and untouched.
    expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
    expect(captured.confirm).not.toHaveBeenCalled();
    expect(native.stopSharingRoute).not.toHaveBeenCalled();
    expect(native.disconnectRoute).not.toHaveBeenCalled();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

const overlaps = (a: MirrorRect, b: MirrorRect) =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

it("keeps the Display card clear of the visible IME rail and the keyboard", () => {
  // The rail a person actually sees with a 200-high IME on a 393x852 window
  // (safe bottom 34): the capsule bottom sits at keyboardTop - 12 - 56. The
  // stage derives this from its real layout, so the test does too.
  const window = { width: 393, height: 852 };
  const safeArea = { top: 0, bottom: 34, left: 0, right: 0 };
  const keyboardHeight = 200;
  const keyboardTop = window.height - keyboardHeight;
  const layout = deriveMirrorLayout({
    window,
    safeArea,
    hinge: null,
    screenReader: false,
    keyboardHeight,
    splitAtFold: true,
  });
  const rail = deriveControlRail({
    window,
    safeArea,
    hinge: null,
    keyboardHeight,
    pane: layout.pictureRect,
    picture: { width: 900, height: 600 },
    zoom: 1,
    capsule: { height: 56, width: Math.min(360, layout.capsule.maxWidth), columnHeight: 56 },
  });
  expect(rail).toEqual({
    kind: "rail",
    slot: "bottom",
    column: false,
    rect: { x: 16.5, y: keyboardTop - 12 - 56, width: 360, height: 56 },
  });
  const visibleRail = rail.kind === "rail" ? rail.rect : { x: 0, y: 0, width: 0, height: 0 };
  expect(visibleRail.y).toBe(584);
  expect(visibleRail.y + visibleRail.height).toBe(640);
  const slot = derivePopoverSlot({
    window,
    safeArea,
    rail: visibleRail,
    bounds: layout.popoverBounds,
    keyboardHeight,
  });
  expect(slot).not.toBeNull();
  const card = slot!.rect;
  expect(overlaps(card, visibleRail)).toBe(false);
  expect(
    overlaps(card, { x: 0, y: keyboardTop, width: window.width, height: keyboardHeight }),
  ).toBe(false);
});

it("clamps a stale rail to the IME-safe rect instead of drawing the card under the keyboard", () => {
  // Separate stale case, same window: a caller still holding the pre-IME
  // bottom rail at y750-806 (and its pre-IME bounds) must not anchor the card
  // at y742 (750 - 8) under the y652 keyboard.
  const staleRail: MirrorRect = { x: 16, y: 750, width: 361, height: 56 };
  const keyboardTop = 852 - 200;
  const slot = derivePopoverSlot({
    window: { width: 393, height: 852 },
    safeArea: { top: 0, bottom: 34, left: 0, right: 0 },
    rail: staleRail,
    // Stale bounds too: the pre-IME card area, which runs under the keyboard.
    bounds: { x: 0, y: 0, width: 393, height: 750 },
    keyboardHeight: 200,
  });
  expect(slot).not.toBeNull();
  const rect = slot!.rect;
  expect(rect.y + rect.height).toBe(keyboardTop);
  expect(overlaps(rect, staleRail)).toBe(false);
  expect(overlaps(rect, { x: 0, y: keyboardTop, width: 393, height: 200 })).toBe(false);
});

it("keeps a trackpad deck rect clear of the rail and the card (pure planner)", () => {
  // The planner contract the mounted seam below only samples: a deck under
  // everything leaves no card at all.
  const inputDeck: MirrorRect = { x: 700, y: 300, width: 60, height: 200 };
  const rail = deriveControlRail({
    window: { width: 1350, height: 900 },
    safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
    hinge: { orientation: "vertical", bent: null, rect: { x: 674, y: 0, width: 8, height: 900 } },
    keyboardHeight: 0,
    pane: { x: 0, y: 0, width: 1350, height: 900 },
    picture: null,
    capsule: { height: 44, width: 400 },
    inputDeck,
  });
  expect(rail.kind).toBe("rail");
  if (rail.kind === "rail") expect(overlaps(rail.rect, inputDeck)).toBe(false);
  expect(
    derivePopoverSlot({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      rail: { x: 16, y: 750, width: 361, height: 56 },
      inputDeck: { x: 0, y: 0, width: 393, height: 820 },
    }),
  ).toBeNull();
});

it("plans the mounted rail and Display card around an input deck", async () => {
  // The pure case above, now through the stage: the right rail keeps the
  // fixed right edge and width, and a deck over its head pushes it down.
  const inputDeck: MirrorRect = { x: 1100, y: 0, width: 250, height: 60 };
  await using ui = await openPopover({
    window: { width: 1350, height: 900 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 674, y: 0, width: 8, height: 900 },
    },
    inputDeck,
  });
  const controlsRect = () => {
    const controls = ui.controls()!;
    return {
      x: Number.parseFloat(controls.style.left || "0"),
      y: Number.parseFloat(controls.style.top || "0"),
      width: Number.parseFloat(controls.style.width || "0"),
      height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
    };
  };
  const cardRect = () => {
    const card = ui.card()!;
    const height = Number.parseFloat(card.style.maxHeight || "0");
    const bottom = Number.parseFloat(card.style.bottom || "NaN");
    return {
      x: Number.parseFloat(card.style.left || "0"),
      y: Number.isNaN(bottom) ? Number.parseFloat(card.style.top || "0") : 900 - bottom - height,
      width: Number.parseFloat(card.style.width || "0"),
      height,
    };
  };

  // The deck really moved the panel: the rail starts one gap below it, and
  // neither the panel nor the card covers any part of it.
  expect(controlsRect()).toEqual({ x: 1194, y: 68, width: 148, height: 56 });
  expect(controlsRect().y).toBe(inputDeck.y + inputDeck.height + 8);
  expect(overlaps(controlsRect(), inputDeck)).toBe(false);
  expect(cardRect()).toEqual({ x: 153, y: 132, width: 360, height: 768 });
  expect(overlaps(cardRect(), inputDeck)).toBe(false);

  // Without a deck the same mount draws the rail at the pill row, and the
  // card opens below it.
  environment.inputDeck = null;
  await ui.rerender();
  expect(controlsRect()).toEqual({ x: 1194, y: 40, width: 148, height: 56 });
  expect(cardRect()).toEqual({ x: 153, y: 104, width: 360, height: 796 });

  // A deck across every card side leaves it no room: the opening retires
  // instead of drawing the card over the deck.
  environment.inputDeck = { x: 0, y: 60, width: 1100, height: 840 };
  await ui.rerender();
  expect(ui.card()).toBeNull();
});

it("cuts the docked Display card above an input deck", async () => {
  // Laptop posture docks the card in the lower half; a trackpad deck at the
  // bottom of it must shorten the card instead of leaving it underneath.
  const inputDeck: MirrorRect = { x: 0, y: 800, width: 800, height: 200 };
  await using ui = await openPopover({
    window: { width: 800, height: 1000 },
    posture: {
      orientation: "horizontal",
      bent: true,
      rect: { x: 0, y: 600, width: 800, height: 8 },
    },
    inputDeck,
  });
  const card = ui.card();
  expect(card).not.toBeNull();
  const cardRect = {
    x: Number.parseFloat(card!.style.left || "0"),
    y: Number.parseFloat(card!.style.top || "0"),
    width: Number.parseFloat(card!.style.width || "0"),
    height: Number.parseFloat(card!.style.maxHeight || "0"),
  };
  // The planned card starts at y696 with 292 of room; the deck cuts it to 104.
  expect(cardRect).toEqual({ x: 120, y: 696, width: 560, height: 104 });
  expect(overlaps(cardRect, inputDeck)).toBe(false);

  // A deck over the card's head leaves nothing to open: the opening retires.
  environment.inputDeck = { x: 0, y: 700, width: 800, height: 300 };
  await ui.rerender();
  expect(ui.card()).toBeNull();
});

it("cuts the fallback column above an input deck", async () => {
  await using ui = await openPopover({ openDisplay: false });
  // A tall measured capsule, so the column has a real stack to keep.
  await act(async () => captured.capsule.onHeight?.(240));
  const inputDeck: MirrorRect = { x: 0, y: 700, width: 390, height: 100 };
  environment.inputDeck = inputDeck;
  await ui.rerender();
  const controls = ui.controls()!;
  const rect = {
    x: Number.parseFloat(controls.style.left || "0"),
    y: Number.parseFloat(controls.style.top || "0"),
    width: Number.parseFloat(controls.style.width || "0"),
    height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
  };
  // The deck vetoes the bottom row; the column keeps its measured stack.
  expect(rect).toEqual({ x: 234, y: 8, width: 148, height: 248 });
  expect(overlaps(rect, inputDeck)).toBe(false);
});

it("keeps the fallback column below an input deck", async () => {
  const inputDeck: MirrorRect = { x: 200, y: 0, width: 190, height: 32 };
  await using ui = await openPopover({ openDisplay: false, inputDeck });
  const drawn = () => {
    const controls = ui.controls()!;
    return {
      x: Number.parseFloat(controls.style.left || "0"),
      y: Number.parseFloat(controls.style.top || "0"),
      width: Number.parseFloat(controls.style.width || "0"),
      height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
    };
  };
  // A deck at the top is not in the row's band, and with no fitted picture
  // the Dock vetoes the bottom row outright: the fixed right column draws
  // below the deck instead of drawing under it, still clear of the deck.
  expect(drawn()).toEqual({ x: 234, y: 40, width: 148, height: 64 });
  expect(overlaps(drawn(), inputDeck)).toBe(false);
});

it("keeps the rail slot and the Display card above the software keyboard", async () => {
  keyboard.visible = true;
  keyboard.height = 240;
  try {
    await using ui = await openPopover({ window: { width: 920, height: 420 } });
    // A wrapped capsule reports 240: the tuck column and the card follow it.
    await act(async () => captured.capsule.onHeight?.(240));
    const keyboardTop = 420 - 240;
    const controls = ui.controls()!;
    const card = ui.card()!;
    expect(ui.toolbars()).toHaveLength(1);
    expect(controls.style.top).toBe("8px");
    expect(
      Number.parseFloat(controls.style.top) + Number.parseFloat(controls.style.maxHeight),
    ).toBeLessThanOrEqual(keyboardTop);
    expect(
      Number.parseFloat(card.style.top) + Number.parseFloat(card.style.maxHeight),
    ).toBeLessThanOrEqual(keyboardTop);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

/** Bring a mounted stage to a live picture and one viewport report. */
async function showPicture(ui: Awaited<ReturnType<typeof openPopover>>, next: Viewport = viewport) {
  await act(async () => ui.emit(screens));
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitViewport(next));
}

const checked = (ui: Awaited<ReturnType<typeof openPopover>>, label: string) =>
  ui.button(label)?.getAttribute("aria-checked");

it("keeps one Fit/Fill switch on the Fold's inner side in book posture", async () => {
  await using ui = await openPopover({
    openDisplay: false,
    window: { width: 673, height: 841 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 336, y: 0, width: 7, height: 841 },
    },
  });
  await showPicture(ui);
  expect(ui.container.querySelectorAll('[aria-label="Fit screen"]')).toHaveLength(1);
  expect(ui.container.querySelectorAll('[aria-label="Fill"]')).toHaveLength(1);
  expect(ui.container.querySelectorAll('[aria-checked="true"]')).toHaveLength(1);
  const controls = ui.controls()!;
  const x = Number.parseFloat(controls.style.left || "0");
  const width = Number.parseFloat(controls.style.width || "0");
  // The crease is x336-343: the whole group stays on one side of it.
  expect(x + width <= 336 || x >= 343).toBe(true);
});

it("keeps the switch, Display and Disconnect together on an external display", async () => {
  for (const window of [
    { width: 768, height: 1024 },
    { width: 1024, height: 768 },
  ]) {
    await using ui = await openPopover({
      openDisplay: false,
      window,
      insets: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    await showPicture(ui, { ...viewport, pane: { width: window.width, height: 600 } });
    const toolbar = ui.toolbars()[0]!;
    // One group: never a wide panel holding only Disconnect.
    for (const label of ["Open display options", "Fit screen", "Fill", "Disconnect"]) {
      expect(
        toolbar.querySelector(`[aria-label="${label}"]`),
        `${window.width} ${label}`,
      ).not.toBeNull();
    }
    expect(ui.container.querySelectorAll('[aria-checked="true"]')).toHaveLength(1);
    expect(checked(ui, "Fill")).toBe("true");
  }
});

it("keeps the switch, Keyboard and Disconnect above an open keyboard", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({
      window: { width: 673, height: 841 },
      insets: { top: 32, bottom: 20, left: 0, right: 0 },
    });
    // The display start asks for control, so the Keyboard/Hide switch exists.
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await ui.press("Close display options");
    await act(async () => ui.share(sharing));
    await act(async () => ui.emit(activeControl));
    await act(async () => ui.emitViewport(viewport));
    const controls = ui.controls()!;
    const top = Number.parseFloat(controls.style.top || "0");
    const height = Number.parseFloat(controls.style.maxHeight || "0");
    const ride = Number.parseFloat(
      /translateY\((-?[\d.]+)px\)/.exec(controls.style.transform)?.[1] ?? "0",
    );
    // The visible rail, not its keyboard-free animation origin.
    expect(top + ride + height).toBeLessThanOrEqual(841 - 300);
    expect(ui.button("Fit screen")).not.toBeNull();
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.button("Disconnect")?.disabled).toBe(false);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps the base across a picture aspect change and moves it only on a choice", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const wide = { ...viewport, zoom: 1.5, coverZoom: 1.923, maxZoom: 9.615, isCover: false };
  await showPicture(ui, wide);
  // Wide picture: the pane is still letterboxed at 1.5, so Fit is selected.
  expect(checked(ui, "Fit screen")).toBe("true");
  expect(checked(ui, "Fill")).toBe("false");
  // A tall picture covers the same pane at the same zoom. Geometry is not a
  // base choice: the switch does not move.
  await act(async () =>
    ui.emitViewport({
      ...wide,
      picture: { width: 600, height: 900 },
      fitted: { width: 333, height: 500 },
      coverZoom: 1.169,
      maxZoom: 5.845,
    }),
  );
  expect(checked(ui, "Fit screen")).toBe("true");
  expect(checked(ui, "Fill")).toBe("false");
  // The switch is the way to change it.
  native.fill.mockResolvedValue({ ...wide, zoom: 1.169, isCover: true });
  await ui.press("Fill");
  expect(checked(ui, "Fit screen")).toBe("false");
  expect(checked(ui, "Fill")).toBe("true");
  expect(ui.container.querySelectorAll('[aria-checked="true"]')).toHaveLength(1);
});

it("holds the picture above the rail through the keyboard-hide animation", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharing));
  // A wide, short picture leaves the bottom row clear of the Dock.
  await act(async () =>
    ui.emitViewport({
      ...viewport,
      picture: { width: 900, height: 200 },
      fitted: { width: 390, height: 87 },
      zoom: 1,
      isFit: true,
    }),
  );
  const pictureBottom = () => {
    const picture = ui.container.querySelector('[role="img"]')!.parentElement!;
    return (
      Number.parseFloat(picture.style.top || "0") + Number.parseFloat(picture.style.height || "0")
    );
  };
  const paintedBottom = () => {
    const controls = ui.controls()!;
    const ride = Number.parseFloat(
      /translateY\((-?[\d.]+)px\)/.exec(controls.style.transform)?.[1] ?? "0",
    );
    return (
      Number.parseFloat(controls.style.top || "0") +
      ride +
      Number.parseFloat(controls.style.maxHeight || "0")
    );
  };

  // The IME is up: the row rides it and the picture ends above the row.
  keyboard.visible = true;
  keyboard.height = 300;
  environment.keyboardLift = -300;
  await ui.rerender();
  const raised = pictureBottom();
  expect(raised).toBeLessThanOrEqual(paintedBottom() - 8 + 0.001);

  // Hide starts: the height is already 0 while the rail is still lifted. The
  // picture keeps the lifted reservation instead of extending under it.
  keyboard.visible = false;
  keyboard.height = 0;
  environment.keyboardReserved = 300;
  await ui.rerender();
  expect(pictureBottom()).toBe(raised);
  expect(pictureBottom()).toBeLessThanOrEqual(paintedBottom() - 8 + 0.001);

  // The hide settles: the lift and the reservation reach the resting row.
  environment.keyboardReserved = null;
  environment.keyboardLift = 0;
  await ui.rerender();
  expect(pictureBottom()).toBeGreaterThan(raised);
  expect(pictureBottom()).toBeLessThanOrEqual(paintedBottom() - 8 + 0.001);
});

it("holds the switch through a pinch, from either base", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const fit = { ...viewport, zoom: 1, isFit: true, isCover: false, fitAvailable: false };
  await showPicture(ui, fit);
  expect(checked(ui, "Fit screen")).toBe("true");
  // From Fit the pinch passes the cover, then an idle cover reading arrives.
  // Without the hold that reading would select Fill.
  for (const zoom of [1.4, 2.6]) {
    await act(async () => ui.emitViewport({ ...fit, zoom, isFit: false, gesture: "pinching" }));
  }
  await act(async () => ui.emitViewport({ ...fit, zoom: 2.6, isFit: false, isCover: true }));
  expect(checked(ui, "Fit screen")).toBe("true");
  expect(checked(ui, "Fill")).toBe("false");
  // The share ends and a new one starts at the cover: the hold is gone, so
  // this cover reading does select Fill.
  await act(async () =>
    ui.emitViewport({
      ...fit,
      pictureReady: false,
      picture: { width: 0, height: 0 },
      isFit: false,
      gesture: "idle",
    }),
  );
  await act(async () =>
    ui.emitViewport({
      ...fit,
      picture: { width: 1200, height: 800 },
      zoom: 2.5,
      isFit: false,
      isCover: true,
    }),
  );
  expect(checked(ui, "Fill")).toBe("true");
  // From Fill it pinches back in, losing the cover reading; still Fill,
  // because no choice was made.
  for (const zoom of [1.6, 1.2]) {
    await act(async () =>
      ui.emitViewport({ ...fit, zoom, isFit: false, isCover: false, gesture: "pinching" }),
    );
  }
  await act(async () => ui.emitViewport({ ...fit, zoom: 1.2, isFit: false, isCover: false }));
  expect(checked(ui, "Fit screen")).toBe("false");
  expect(checked(ui, "Fill")).toBe("true");
});

it("reopens the Display card without duplicating the switch or losing its selection", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await showPicture(ui);
  await ui.press("Open display options");
  expect(ui.button("Fit screen")).toBeNull();
  expect(ui.button("Fill")).toBeNull();
  await ui.press("Close display options");
  expect(ui.container.querySelectorAll('[aria-label="Fit screen"]')).toHaveLength(1);
  expect(ui.container.querySelectorAll('[aria-label="Fill"]')).toHaveLength(1);
  expect(checked(ui, "Fill")).toBe("true");
});

it("names Fit for the shared window and keeps one selection", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit(screens));
  await act(async () => ui.share(approved));
  await act(async () => ui.emitViewport({ ...viewport, zoom: 1, isFit: true, isCover: false }));
  expect(ui.button("Fit window")).not.toBeNull();
  expect(ui.button("Fit screen")).toBeNull();
  expect(ui.container.querySelectorAll('[aria-checked="true"]')).toHaveLength(1);
});

it("runs Fit and Fill from the one switch on the mounted picture", async () => {
  await using ui = await openPopover({ openDisplay: false });
  // Android's view commands take no options object; iOS keeps { animated }.
  const commandArgs = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? [] : [{ animated: true }];
  const fitted = {
    ...viewport,
    zoom: 1,
    isFit: true,
    isCover: false,
    fitAvailable: false,
  };
  await showPicture(ui, fitted);
  native.fit.mockResolvedValue(fitted);
  // Already whole: Fit is selected and repeats no native command.
  expect(checked(ui, "Fit screen")).toBe("true");
  await ui.press("Fit screen");
  expect(native.fit).not.toHaveBeenCalled();
  native.fill.mockResolvedValue({ ...viewport, zoom: 2, isFit: false, isCover: true });
  await ui.press("Fill");
  expect(native.fill).toHaveBeenCalledExactlyOnceWith(...commandArgs);
  expect(checked(ui, "Fill")).toBe("true");
  native.fit.mockResolvedValue(fitted);
  await ui.press("Fit screen");
  expect(native.fit).toHaveBeenCalledExactlyOnceWith(...commandArgs);
  expect(checked(ui, "Fit screen")).toBe("true");
});

/**
 * Bring the stage to an active control grant: the share starts from the
 * Display card, which is what asks the Mac for control, then the IME opens.
 */
async function startSharedControl(ui: Awaited<ReturnType<typeof openPopover>>) {
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharing));
  await act(async () => ui.emit(activeControl));
  await act(async () => ui.emitViewport(viewport));
}

it("draws one item set in every posture, with and without an active grant", async () => {
  // The grant changes what can act, never what exists. Tabletop docks the
  // capsule in the deck; flat and book share the floating row.
  const postures: Array<{ name: string; posture: (typeof environment)["posture"] }> = [
    { name: "flat", posture: null },
    {
      name: "book",
      posture: {
        orientation: "vertical",
        bent: true,
        rect: { x: 300, y: 0, width: 8, height: 844 },
      },
    },
    {
      name: "tabletop",
      posture: {
        orientation: "horizontal",
        bent: true,
        rect: { x: 0, y: 422, width: 390, height: 8 },
      },
    },
  ];
  type Entry = {
    name: string;
    granted: boolean;
    items: Array<string | null>;
    keyboardDisabled: boolean | null;
    inputDisabled: boolean | null;
  };
  const entries: Entry[] = [];
  for (const vector of postures) {
    for (const granted of [false, true]) {
      await using ui = await openPopover({ posture: vector.posture });
      await act(async () => ui.emit(screens));
      await ui.press("Studio");
      await ui.press("Close display options");
      await act(async () => ui.share(sharing));
      if (granted) await act(async () => ui.emit(activeControl));
      await act(async () => ui.emitViewport(viewport));
      const toolbar = ui.toolbars()[0]!;
      entries.push({
        name: `${vector.name} ${granted ? "grant" : "no grant"}`,
        granted,
        items: [...toolbar.querySelectorAll("button")].map((b) => b.getAttribute("aria-label")),
        keyboardDisabled:
          toolbar.querySelector('[aria-label="Show keyboard"]')?.hasAttribute("disabled") ?? null,
        inputDisabled:
          toolbar.querySelector('[aria-label="Input mode"]')?.hasAttribute("disabled") ?? null,
      });
    }
  }

  const canonical = entries[0]!;
  for (const entry of entries) {
    expect(entry.items, entry.name).toEqual(canonical.items);
    // Display, Keyboard, Input mode, Fit, Fill, Disconnect: the same six in
    // every posture and grant state.
    expect(entry.items, entry.name).toHaveLength(6);
    expect(entry.keyboardDisabled, entry.name).not.toBeNull();
    expect(entry.inputDisabled, entry.name).not.toBeNull();
    // The grant only changes disabled: no chip appears or disappears.
    expect(entry.keyboardDisabled, entry.name).toBe(!entry.granted);
    expect(entry.inputDisabled, entry.name).toBe(!entry.granted);
  }
});

/**
 * The mounted rail across the three device classes: one rail, one item set.
 * Platform.OS is folded per run (iOS here), so the Galaxy vector is the
 * phone-width cover screen; an iPad-width pane would take the iOS top row.
 */
type RailDevice = {
  readonly device: "Duo" | "iPad" | "Galaxy";
  readonly name: string;
  readonly window: { width: number; height: number };
  readonly insets: { top: number; bottom: number; left: number; right: number };
  readonly posture: (typeof environment)["posture"];
  /** The rail's exact drawn rect: one docking rule per device class. */
  readonly rail: MirrorRect;
};

const railDevices: readonly RailDevice[] = [
  {
    device: "Duo",
    name: "Duo portrait",
    window: { width: 900, height: 1350 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 446, y: 0, width: 8, height: 1350 },
    },
    // The right screen's column: 148 wide at the right edge, under the pill.
    rail: { x: 744, y: 72, width: 148, height: 56 },
  },
  {
    device: "Duo",
    name: "Duo landscape",
    window: { width: 1350, height: 900 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 671, y: 0, width: 8, height: 900 },
    },
    rail: { x: 1194, y: 72, width: 148, height: 56 },
  },
  {
    device: "iPad",
    name: "iPad portrait",
    window: { width: 820, height: 1180 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    posture: null,
    // The home indicator owns the bottom: the row sits on the top safe edge.
    rail: { x: 230, y: 32, width: 360, height: 56 },
  },
  {
    device: "iPad",
    name: "iPad landscape",
    window: { width: 1180, height: 820 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    posture: null,
    rail: { x: 410, y: 32, width: 360, height: 56 },
  },
  {
    device: "Galaxy",
    name: "Galaxy cover portrait",
    window: { width: 412, height: 915 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: null,
    // The thumb row above the Android gesture area.
    rail: { x: 26, y: 827, width: 360, height: 56 },
  },
  {
    device: "Galaxy",
    name: "Galaxy cover landscape",
    window: { width: 915, height: 412 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: null,
    rail: { x: 277.5, y: 324, width: 360, height: 56 },
  },
];

/** The one capsule item set, in its one order. */
const RAIL_ITEMS = [
  "Open display options",
  "Show keyboard",
  "Input mode",
  "Fit screen",
  "Fill",
  "Disconnect",
];

/**
 * A wide, short picture: its Dock keeps to the bottom of the pane and leaves
 * the bottom rail's row free in every vector.
 */
const railViewport: Viewport = {
  ...viewport,
  picture: { width: 1512, height: 300 },
  fitted: { width: 390, height: 77 },
  zoom: 1,
  isFit: true,
  isCover: false,
};

const railRect = (ui: Awaited<ReturnType<typeof openPopover>>): MirrorRect => {
  const controls = ui.controls()!;
  return {
    x: Number.parseFloat(controls.style.left || "0"),
    y: Number.parseFloat(controls.style.top || "0"),
    width: Number.parseFloat(controls.style.width || "0"),
    height: Number.parseFloat(controls.style.maxHeight || controls.style.height || "0"),
  };
};

const railButtons = (ui: Awaited<ReturnType<typeof openPopover>>) => [
  ...ui.toolbars()[0]!.querySelectorAll<HTMLButtonElement>("button"),
];

const railItems = (ui: Awaited<ReturnType<typeof openPopover>>) =>
  railButtons(ui).map((button) => button.getAttribute("aria-label"));

/** Bring one device vector to a shared picture, with no Display card open. */
async function mountSharedRail(device: RailDevice, options: { inputDeck?: MirrorRect } = {}) {
  const ui = await openPopover({
    window: device.window,
    insets: device.insets,
    posture: device.posture,
    inputDeck: options.inputDeck,
    openDisplay: false,
  });
  await act(async () => ui.emit(screens));
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitViewport(railViewport));
  return ui;
}

/**
 * The same vector through the Display card: selecting a display is what makes
 * the Mac's control grant addressable, so only this mount can arm the chips.
 */
async function mountGrantRail(device: RailDevice, granted: boolean) {
  const ui = await openPopover({
    window: device.window,
    insets: device.insets,
    posture: device.posture,
  });
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharing));
  if (granted) await act(async () => ui.emit(activeControl));
  await act(async () => ui.emitViewport(railViewport));
  return ui;
}

it("mounts the Duo rail as the right column under the pill in both orientations", async () => {
  for (const device of railDevices.filter((entry) => entry.device === "Duo")) {
    await using ui = await mountSharedRail(device);
    expect(railRect(ui), device.name).toEqual(device.rail);
    // The column is wholly on the right screen, past the crease.
    const creaseRight = device.posture!.rect.x + device.posture!.rect.width;
    expect(railRect(ui).x, device.name).toBeGreaterThanOrEqual(creaseRight);
    expect(railItems(ui), device.name).toEqual(RAIL_ITEMS);
    // No grant: the gated chips draw disabled, never absent.
    expect(ui.button("Show keyboard")?.disabled, device.name).toBe(true);
    expect(ui.button("Input mode")?.disabled, device.name).toBe(true);
  }
});

// An iPad vector is an iOS run: the react project folds Platform.OS, and an
// Android build puts the same pane's row on the bottom edge.
it.skipIf(process.env.T3_MOBILE_TEST_PLATFORM === "android")(
  "mounts the iPad rail on the top edge in portrait and landscape",
  async () => {
    for (const device of railDevices.filter((entry) => entry.device === "iPad")) {
      await using ui = await mountSharedRail(device);
      expect(railRect(ui), device.name).toEqual(device.rail);
      // The home indicator owns the bottom: the row sits under the top safe edge.
      expect(railRect(ui).y, device.name).toBe(device.insets.top + 8);
      expect(railItems(ui), device.name).toEqual(RAIL_ITEMS);
      expect(ui.button("Show keyboard")?.disabled, device.name).toBe(true);
      expect(ui.button("Input mode")?.disabled, device.name).toBe(true);
    }
  },
);

it("mounts the Galaxy rail as the bottom row in portrait and landscape", async () => {
  for (const device of railDevices.filter((entry) => entry.device === "Galaxy")) {
    await using ui = await mountSharedRail(device);
    expect(railRect(ui), device.name).toEqual(device.rail);
    // The row rides the Android gesture edge, one 12 pt gap above it.
    expect(railRect(ui).y + railRect(ui).height, device.name).toBe(
      device.window.height - device.insets.bottom - 12,
    );
    expect(railItems(ui), device.name).toEqual(RAIL_ITEMS);
    expect(ui.button("Show keyboard")?.disabled, device.name).toBe(true);
    expect(ui.button("Input mode")?.disabled, device.name).toBe(true);
  }
});

it("moves each mounted rail off a trackpad deck instead of drawing over it", async () => {
  for (const device of railDevices) {
    // A deck exactly where the rail would sit: the planner must move it.
    const deck = device.rail;
    await using ui = await mountSharedRail(device, { inputDeck: deck });
    expect(railRect(ui), device.name).not.toEqual(deck);
    expect(overlaps(railRect(ui), deck), device.name).toBe(false);
    expect(ui.toolbars(), device.name).toHaveLength(1);
    expect(railItems(ui), device.name).toEqual(RAIL_ITEMS);
  }
});

it("keeps the picture above the painted rail through a shrinking keyboard", async () => {
  // The reservation only shapes a bottom rail (the row that rides the IME).
  const device = railDevices.find((entry) => entry.name === "Galaxy cover portrait")!;
  await using ui = await mountSharedRail(device);
  const pictureBottom = () => {
    const picture = ui.container.querySelector('[role="img"]')!.parentElement!;
    return (
      Number.parseFloat(picture.style.top || "0") + Number.parseFloat(picture.style.height || "0")
    );
  };
  const paintedRailTop = () => {
    const controls = ui.controls()!;
    const ride = Number.parseFloat(
      /translateY\((-?[\d.]+)px\)/.exec(controls.style.transform)?.[1] ?? "0",
    );
    return Number.parseFloat(controls.style.top || "0") + ride;
  };
  const safeBottom = device.insets.bottom;
  keyboard.visible = true;
  keyboard.height = 340;
  environment.keyboardLift = -(340 - safeBottom);
  try {
    await ui.rerender();
    const raised = pictureBottom();
    expect(raised).toBeLessThanOrEqual(paintedRailTop() - 8 + 0.001);

    // A shrink to 320: the accepted height drops at once while the lift is
    // still animating down from 340. The reservation holds the old lifted
    // slot, so the picture cannot grow under the row mid-animation.
    keyboard.height = 320;
    environment.keyboardReserved = 340;
    environment.keyboardLift = -(340 - safeBottom);
    await ui.rerender();
    expect(pictureBottom()).toBe(raised);
    expect(pictureBottom()).toBeLessThanOrEqual(paintedRailTop() - 8 + 0.001);

    // The did event settles: reservation and lift reach the new, lower row.
    environment.keyboardReserved = null;
    environment.keyboardLift = -(320 - safeBottom);
    await ui.rerender();
    expect(pictureBottom()).toBeGreaterThan(raised);
    expect(pictureBottom()).toBeLessThanOrEqual(paintedRailTop() - 8 + 0.001);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
    environment.keyboardLift = 0;
    environment.keyboardReserved = null;
  }
});

it("keeps one mounted item set across device classes, changing only disabled with the grant", async () => {
  for (const device of railDevices) {
    const states: Array<{
      labels: Array<string | null>;
      disabled: Record<string, boolean>;
    }> = [];
    for (const granted of [false, true]) {
      await using ui = await mountGrantRail(device, granted);
      const buttons = railButtons(ui);
      states.push({
        labels: buttons.map((button) => button.getAttribute("aria-label")),
        disabled: Object.fromEntries(
          buttons.map((button) => [
            button.getAttribute("aria-label")!,
            button.hasAttribute("disabled"),
          ]),
        ),
      });
    }
    const [noGrant, grant] = states as [(typeof states)[number], (typeof states)[number]];
    expect(noGrant.labels, device.name).toEqual(RAIL_ITEMS);
    // The grant changes what can act, never what exists or its order.
    expect(grant.labels, device.name).toEqual(noGrant.labels);
    for (const label of RAIL_ITEMS) {
      if (label === "Show keyboard" || label === "Input mode") {
        expect(noGrant.disabled[label], `${device.name} ${label} no grant`).toBe(true);
        expect(grant.disabled[label], `${device.name} ${label} grant`).toBe(false);
      } else {
        expect(grant.disabled[label], `${device.name} ${label}`).toBe(noGrant.disabled[label]);
      }
    }
  }
});

it("keeps the key row out of the Display card until control is active", async () => {
  await using ui = await openPopover();
  // A live picture with no control grant draws no key row.
  await showPicture(ui);
  expect(ui.button("Escape key")).toBeNull();
  expect(ui.button("Return key")).toBeNull();
});

it("names every key row button in the mounted Display card", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await ui.press("Open display options");
  const row = ui.container.querySelector<HTMLElement>('[role="toolbar"][aria-label="Key row"]');
  expect(row).not.toBeNull();
  // Each key keeps its full accessible name over the short glyph face.
  expect(
    [...row!.querySelectorAll("button")].map((button) => button.getAttribute("aria-label")),
  ).toEqual([
    "Escape key",
    "Tab key",
    "Arrow left key",
    "Arrow down key",
    "Arrow up key",
    "Arrow right key",
    "Return key",
  ]);
});

it("sends each key row usage through the HID key path and never asks for control", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await ui.press("Open display options");
  const usages: Record<string, number> = {
    "Escape key": 41,
    "Tab key": 43,
    "Arrow left key": 80,
    "Arrow down key": 81,
    "Arrow up key": 82,
    "Arrow right key": 79,
    "Return key": 40,
  };
  for (const [label, usage] of Object.entries(usages)) {
    await ui.press(label);
    expect(native.sendRouteKey).toHaveBeenLastCalledWith(
      "fixture-owner",
      "fixture-focus",
      usage,
      0,
      activeControl.screen.controlRevision,
    );
  }
  expect(native.sendRouteKey).toHaveBeenCalledTimes(7);
  // Keys are input only: no control or permission ask rides a press.
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("draws the real capsule in the anchored rail with Keyboard, Input mode and Stop reachable", async () => {
  await using ui = await openPopover({
    window: { width: 844, height: 390 },
    insets: { top: 0, bottom: 0, left: 0, right: 0 },
  });
  await startSharedControl(ui);
  // The IME opens afterwards: 390 - 290 leaves a 100 pt strip above it, which
  // still holds the one anchored column at the right safe edge.
  keyboard.visible = true;
  keyboard.height = 290;
  try {
    await ui.rerender();
    environment.realCapsule = true;
    await ui.rerender();

    const controls = ui.controls()!;
    // The horizontal rail on the native bottom edge (an iPhone-width pane on
    // iOS keeps the thumb row), clear of the IME below.
    expect({
      x: controls.style.left,
      y: controls.style.top,
      width: controls.style.width,
    }).toEqual({ x: "242px", y: "32px", width: "360px" });
    expect(
      Number.parseFloat(controls.style.top) + Number.parseFloat(controls.style.maxHeight),
    ).toBeLessThanOrEqual(390 - 290);

    const toolbar = ui.toolbars()[0]!;
    const buttons = [...toolbar.querySelectorAll<HTMLButtonElement>("button")];
    const keyboardButton = toolbar.querySelector<HTMLButtonElement>(
      '[role="switch"][aria-label="Show keyboard"]',
    );
    const inputModeButton = toolbar.querySelector<HTMLButtonElement>(
      '[role="switch"][aria-label="Input mode"]',
    );
    expect(keyboardButton).not.toBeNull();
    expect(inputModeButton).not.toBeNull();
    // Focus order: Display, Keyboard/Hide, Input mode, the one zoom switch and
    // finally Stop/Disconnect.
    expect(buttons).toHaveLength(6);
    expect(buttons[0]?.getAttribute("aria-label")).toContain("Open options");
    expect(buttons.indexOf(keyboardButton!)).toBe(1);
    expect(buttons.indexOf(inputModeButton!)).toBe(2);
    expect(buttons[3]?.getAttribute("aria-label")).toBe("Fit screen");
    expect(buttons[4]?.getAttribute("aria-label")).toBe("Fill");
    expect(buttons.at(-1)?.getAttribute("aria-label")).toContain("Disconnect");
    // Stop stays reachable while the column is up.
    expect(buttons.at(-1)?.hasAttribute("disabled")).toBe(false);
    // The real switch's role, name and state.
    expect(keyboardButton!.getAttribute("role")).toBe("switch");
    expect(keyboardButton!.getAttribute("aria-label")).toBe("Show keyboard");
    expect(keyboardButton!.getAttribute("aria-checked")).toBe("false");
    expect(keyboardButton!.hasAttribute("disabled")).toBe(false);
    // The grant is live and the native path exists: the chip can act and
    // starts on the native default.
    expect(inputModeButton!.textContent).toContain("Direct Touch");
    expect(inputModeButton!.hasAttribute("disabled")).toBe(false);

    // The Mac reports the keyboard responder: the same switch reads checked.
    await act(async () =>
      ui.emit({
        ...activeControl,
        screen: { ...activeControl.screen, controlKeyboard: true },
      }),
    );
    expect(ui.button("Hide keyboard")?.getAttribute("aria-checked")).toBe("true");
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("draws a real bounded sheet when the handle has no column", async () => {
  keyboard.visible = true;
  keyboard.height = 290;
  try {
    // 844x390, IME 290: a wrapped 340 pt capsule cannot hold the rail, and the
    // safe sheet still holds 84.
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 844, height: 390 },
      insets: { top: 0, bottom: 20, left: 0, right: 0 },
    });
    await act(async () => captured.capsule.onHeight?.(340));
    await ui.press("Show controls");
    const controls = ui.controls();
    expect(controls).not.toBeNull();
    // The renderer uses the sheet rect, not the 44 pt handle.
    expect(Number.parseFloat(controls!.style.maxHeight || controls!.style.height || "0")).toBe(84);
    expect(ui.button("Disconnect")).not.toBeNull();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps the 39 pt case explicit: the handle stays the surface and no chip is invented", async () => {
  await using ui = await openPopover({
    window: { width: 844, height: 390 },
    insets: { top: 0, bottom: 0, left: 0, right: 0 },
  });
  await startSharedControl(ui);
  // 390 - 335 = 55 pt of strip above the IME; keeping 8 pt off it leaves 39,
  // below the 48 pt shared gate and the 56 pt capsule row. A dropped margin
  // would give 47 - an iOS 44 target, not Android's 48 - so no external safe
  // surface is adopted. OPEN CASE: the handle remains the whole control.
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    await ui.rerender();
    environment.realCapsule = true;
    await ui.rerender();
    await ui.press("Show controls");
    expect(ui.toolbars()).toHaveLength(0);
    expect(ui.button("Show keyboard")).toBeNull();
    expect(ui.button("Show controls")).not.toBeNull();
    const controls = ui.controls()!;
    // The tuck handle is the platform minimum: 44 pt on iOS (the iOS minimum,
    // which is exactly why it fits the 55 pt strip), 48 dp on Android.
    const tuck = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? 48 : 44;
    expect({
      x: controls.style.left,
      y: controls.style.top,
      width: controls.style.width,
      height: controls.style.maxHeight,
    }).toEqual({
      x: `${844 - 8 - tuck}px`,
      y: "8px",
      width: `${tuck}px`,
      height: `${tuck}px`,
    });
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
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
  expect(native.changeQualityField).toHaveBeenCalledExactlyOnceWith("bitrate", 25_000_000);
  expect(ui.button("High, 25 Mbps")!.getAttribute("aria-selected")).toBe("true");
  // One session: a quality pick never shares, stops or reconnects anything.
  expect(native.shareRoute).not.toHaveBeenCalled();
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
});

it("keeps a refused preset unselected and says which one the Mac kept", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  native.changeQualityField.mockResolvedValueOnce({
    field: "bitrate",
    requested: 150_000_000,
    applied: false,
    settings: hostSettingsState(15_000_000),
  });
  await ui.press("Extreme, 150 Mbps");
  expect(ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps")).not.toBeNull();
  expect(ui.button("Extreme, 150 Mbps")!.getAttribute("aria-selected")).toBe("false");
  expect(ui.card()!.textContent).toContain("The Mac kept Balanced; Extreme is not supported.");
});

it("changes the frame rate and the resolution as separate host fields", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  await ui.press("120 fps");
  expect(native.changeQualityField).toHaveBeenCalledExactlyOnceWith("maxFPS", 120);
  expect(native.changeQuality).not.toHaveBeenCalled();
  // The answer readback now shows 120 as this device's pin.
  expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("true");
  await ui.press("Standard");
  expect(native.changeQualityField).toHaveBeenLastCalledWith("captureScale", 1);
});

it("keeps a refused frame rate unselected and says which one the Mac kept", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  native.changeQualityField.mockResolvedValueOnce({
    field: "maxFPS",
    requested: 120,
    applied: false,
    settings: hostSettingsState(15_000_000),
  });
  await ui.press("120 fps");
  expect(ui.button("Auto. The Mac's now: 60 fps")!.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("120 fps")!.getAttribute("aria-selected")).toBe("false");
  expect(ui.card()!.textContent).toContain("The Mac kept 60 fps; 120 fps is not supported.");
});

it("keeps the quality section across a display change without touching the session", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  await act(async () => ui.emit(screens));
  expect(ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps")).not.toBeNull();
  expect(native.changeQuality).not.toHaveBeenCalled();
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("keeps the Mac's quality across pinch and rotation viewport events", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  // A pinch changes the zoom; a rotation changes the pane. Both only report a
  // viewport, and neither is a quality state of its own.
  await act(async () => ui.emitViewport(viewport));
  await act(async () =>
    ui.emitViewport({
      ...viewport,
      zoom: 1.5,
      coverZoom: 1.923,
      maxZoom: 9.615,
      pane: { width: 844, height: 390 },
      isCover: false,
    }),
  );
  const auto = ui.button("Auto. The Mac's quality now: Balanced · 15 Mbps");
  expect(auto).not.toBeNull();
  expect(auto!.getAttribute("aria-selected")).toBe("true");
  expect(ui.button("High, 25 Mbps")).not.toBeNull();
  expect(native.getHostSettings).toHaveBeenCalledTimes(1);
  expect(native.changeQuality).not.toHaveBeenCalled();
  expect(native.shareRoute).toHaveBeenCalledTimes(1);
});

it("lays every quality row out on a book-fold pane, on one side of the crease", async () => {
  await using ui = await openPopover();
  // openPopover starts from a clean environment; the fold is applied like the
  // candidate's own book-crease test: set it, then rerender.
  environment.posture = {
    orientation: "vertical",
    bent: true,
    rect: { x: 315, y: 0, width: 8, height: 844 },
  };
  await ui.rerender();
  try {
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

/** A valid control revision per presentation, as the native side mints them. */
const controlRevision = (digit: number) =>
  `${String(digit).repeat(8)}-${String(digit).repeat(4)}-4${String(digit).repeat(3)}-8${String(digit).repeat(3)}-${String(digit).repeat(12)}`;

const sharingStartedDisplay = { ...sharing, displayId: "a" } as const;

const controlled = (consent: "available" | "active", revision: string): Sources => ({
  ...screens,
  window: { offered: false },
  siblings: [],
  screen: {
    ...screens.screen,
    canControl: true,
    controlState: consent,
    controlRevision: revision,
    ...(consent === "active" ? { controlKeyboard: false } : {}),
  },
});

it("asks for no control when the Mac allows none", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharing));
  await act(async () => ui.emit(screens));
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("keeps the one ask on an active grant and offers no view-only choice", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharingStartedDisplay));
  const revision = controlRevision(1);
  // The Mac offers input: the explicit open asks exactly once.
  await act(async () => ui.emit(controlled("available", revision)));
  expect(native.requestRouteControl).toHaveBeenCalledTimes(1);
  await act(async () => ui.emit(controlled("active", revision)));
  await ui.press("Open display options");
  // The grant is live: the card shows no input-mode chip and no view-only
  // choice, and it never re-asks.
  expect(ui.card()?.querySelector('[role="text"]')).toBeNull();
  expect(ui.card()?.textContent ?? "").not.toContain("View only");
  expect(native.requestRouteControl).toHaveBeenCalledTimes(1);
});

it("never re-asks after the grant is revoked", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.press("Close display options");
  await act(async () => ui.share(sharingStartedDisplay));
  await act(async () => ui.emit(controlled("available", controlRevision(1))));
  await act(async () => ui.emit(controlled("active", controlRevision(1))));
  // The Mac revokes the grant and offers input again under a new revision.
  await act(async () => ui.emit(controlled("available", controlRevision(2))));
  expect(native.requestRouteControl).toHaveBeenCalledTimes(1);
});

it("asks for no control on a window share", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  await act(async () => {
    ui.emit(pending);
    ui.share({ phase: "starting", target: "window" });
  });
  await act(async () => ui.emit(choiceOffer));
  await ui.press("Fixture, Draft");
  native.getShareState.mockResolvedValue(approved);
  await act(async () => ui.share(approved));
  await act(async () => frame.resolve());
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});
