import { act, type CSSProperties, type ReactNode, type RefObject } from "react";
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
import type { MirrorRouteInactive } from "./mirrorPresence";
import { MIRROR_KEEP_AWAKE_IDLE_MS, MIRROR_KEEP_AWAKE_TAG } from "./mirrorKeepAwake";
import { helpPanelMinimums } from "./MirrorChromeSurface";
import { deriveMirrorLayout, derivePopoverSlot, type MirrorRect } from "./mirrorLayout.ts";
import { MIRROR_RECHOICE_SETTLE_MS } from "./mirrorZoomAccess.ts";

// The native menu is a view the platform draws; its JS module is not a web
// dependency, so tests stand in a passthrough that keeps its trigger.
// The native menu draws its rows after a press; here the trigger opens them
// in place, and each row dispatches by id exactly as MenuView reports it.
vi.mock("../../components/ui/Menu", async () => {
  const { createElement, useState } = await import("react");
  type Row = {
    id?: string;
    title: string;
    subtitle?: string;
    state?: string;
    attributes?: { disabled?: boolean };
    subactions?: Row[];
  };
  const rows = (
    list: Row[],
    onPressAction?: (event: { nativeEvent: { event: string } }) => void,
  ): ReactNode[] =>
    list.map((row) =>
      createElement(
        "div",
        { key: row.id ?? row.title },
        createElement(
          "button",
          {
            "aria-label": row.title,
            "aria-valuetext": row.subtitle ?? row.state,
            "aria-checked": row.state === undefined ? undefined : row.state === "on",
            "aria-selected": row.state === undefined ? undefined : row.state === "on",
            "aria-disabled": row.attributes?.disabled === true ? "true" : "false",
            role: "menuitem",
            "data-disabled": row.attributes?.disabled === true ? "true" : undefined,
            disabled: row.attributes?.disabled === true,
            onClick: () => {
              if (row.id !== undefined) onPressAction?.({ nativeEvent: { event: row.id } });
            },
          },
          row.title,
        ),
        row.subactions === undefined ? null : rows(row.subactions, onPressAction),
      ),
    );
  return {
    Menu: (props: {
      children?: ReactNode;
      actions?: Row[];
      onPressAction?: (event: { nativeEvent: { event: string } }) => void;
    }) => {
      const [open, setOpen] = useState(false);
      return createElement(
        "div",
        null,
        createElement("div", { onClickCapture: () => setOpen(true) }, props.children),
        open && props.actions !== undefined
          ? createElement("div", { role: "menu" }, rows(props.actions, props.onPressAction))
          : null,
      );
    },
  };
});

/** The inlined Platform.OS of this transform, as other platform tests read it. */
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

const environment = vi.hoisted(() => ({
  screenReader: true,
  /** The route's interactive and foreground props (AppState is not driven here). */
  active: true,
  foreground: true,
  /**
   * The live route-activity answer. It can disagree with `active` for one
   * commit: navigation blur has happened but React has not re-rendered yet.
   */
  routeActive: true,
  /** The drawn controls' keyboard-ride offset (the real hook's Animated.Value). */
  keyboardLift: 0,
  /** The lifted slot held during a hide; null follows the visible height. */
  keyboardReserved: null as number | null,
  window: { width: 390, height: 844 },
  insets: { top: 0, left: 0, right: 0, bottom: 0 },
  /** Stage-local native metrics; the observer publishes them when set. */
  metrics: null as {
    width: number;
    height: number;
    hasHinge?: boolean;
    horizontalSizeClass: "compact" | "regular";
    verticalSizeClass?: "compact" | "regular";
    verticalBarEdge: "none" | "left" | "right";
    safeArea: { top: number; bottom: number; left: number; right: number };
    reservedRegions: readonly {
      kind: "division" | "occlusion";
      x: number;
      y: number;
      width: number;
      height: number;
    }[];
    bottomBarInset?: number;
    rightBarInsets?: { top: number; bottom: number; left: number; right: number };
  } | null,
  /** The system font scale the stage lays out at. */
  fontScale: 1,
  manual: false,
  /** The form factor Platform reports: pad by default, phone for iPhone cases. */
  isPad: true,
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

const keepAwake = vi.hoisted(() => ({
  activate: vi.fn(async (_tag: string) => {}),
  deactivate: vi.fn(async (_tag: string) => {}),
}));

vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: keepAwake.activate,
  deactivateKeepAwake: keepAwake.deactivate,
}));

const clipboardRead = vi.hoisted(() => vi.fn<() => Promise<string>>(async () => ""));

const native = vi.hoisted(() => ({
  setMirrorAudio: vi.fn(async () => {}),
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
  takeRouteControl: vi.fn<(owner: string, focus: string) => Promise<void>>(),
  stopRouteControl: vi.fn<(owner: string, focus: string, revision: string) => Promise<void>>(),
  setOnlyDisplay:
    vi.fn<(owner: string, focus: string, revision: string, enabled: boolean) => Promise<void>>(),
  setRouteKeyboard:
    vi.fn<(owner: string, focus: string, visible: boolean, revision: string) => Promise<void>>(),
  dismissKeyboard: vi.fn<() => Promise<void>>(),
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
  sendRouteText:
    vi.fn<(owner: string, focus: string, text: string, revision: string) => Promise<void>>(),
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
  /** The mounted picture's ref lifecycle: one attach per native view mount. */
  viewAttaches: 0,
  viewDetaches: 0,
  /** Commands that reached a specific mounted picture, in order. */
  viewCommands: [] as Array<{ view: number; command: string }>,
  /** The newest mounted picture's accessibility action: `zoom.run` behind it. */
  viewAccessibilityAction: null as ((actionName: string) => void) | null,
  /** Route-focus starts, so a duplicate session shows as a second one. */
  focusStarts: 0,
  /** Live Android hardware-Back listeners, newest last. */
  back: [] as Array<() => boolean>,
  /** The stage's removal-guard listeners, as registered on the navigator. */
  beforeRemove: [] as Array<{
    event: string;
    listener: (event: { preventDefault: () => void; data: { action: unknown } }) => void;
  }>,
  /** The stage root's touch capture, the stage's one activity notifier. */
  touchCapture: null as (() => void) | null,
}));

/**
 * Component render counts for the idle-cost cases: how many times the stage
 * itself and its heaviest always-or-often mounted children actually ran for
 * one native event. Plain numbers, reset by each openPopover().
 */
const renderCounts = vi.hoisted(() => ({ stage: 0, topBar: 0, popover: 0 }));

// The session hook runs exactly once per MirrorStage render: a counter around
// it counts the stage's own renders, including the ones a state update inside
// it starts (a wrapper component would only see the parent-driven ones).
vi.mock("./useMirrorSession", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./useMirrorSession")>();
  return {
    ...actual,
    useMirrorSession: (...args: Parameters<typeof actual.useMirrorSession>) => {
      renderCounts.stage += 1;
      return actual.useMirrorSession(...args);
    },
  };
});

vi.mock("./MirrorDisplayPopover", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./MirrorDisplayPopover")>();
  return {
    MirrorDisplayPopover: (props: Parameters<typeof actual.MirrorDisplayPopover>[0]) => {
      renderCounts.popover += 1;
      return actual.MirrorDisplayPopover(props);
    },
  };
});

vi.mock("./MirrorChromeSurface", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./MirrorChromeSurface")>();
  return {
    ...actual,
    MirrorTopBar: (props: Parameters<typeof actual.MirrorTopBar>[0]) => {
      renderCounts.topBar += 1;
      return actual.MirrorTopBar(props);
    },
  };
});

let live = false;
let gatherOnMatch = true;
let loadState: "loading" | "failed" | "ready" = "ready";
const retryLoad = vi.fn();
let viewStream: {
  accessibilityActions?: readonly { name: string; label?: string }[];
  startAt?: string;
  onTakeControl?: () => void;
  maxFrameRate?: number;
  maxStreamLongEdge?: number;
  matchRequestSize?: { width: number; height: number };
} = {};
let owner = "fixture-owner";
let connectCalls = 0;
/** Native event listeners still attached; a remove detaches for real here. */
const activeNativeListeners = new Set<unknown>();
const connected = () => ({
  phase: "connected",
  macId: "fixture-mac",
  macName: "Studio",
  owner,
});

function emitNative(event: string, value: unknown) {
  for (const [name, listener] of native.addListener.mock.calls) {
    if (name === event) listener(value);
  }
}

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    appearance: { baseFontSize: 16 },
    isReady: loadState === "ready",
    preferencesLoadState: { status: loadState, canRetry: loadState === "failed" },
    retryPreferencesLoad: retryLoad,
    mirrorGatherOnMatch: gatherOnMatch,
    setMirrorGatherOnMatch: (value: boolean) => {
      gatherOnMatch = value;
    },
    mirrorFrameRate: environment.manual ? 30 : "auto",
    mirrorMaxStreamLongEdge: environment.manual ? 3840 : 0,
    setMirrorFrameRate: () => {},
  }),
}));
vi.mock("expo-clipboard", () => ({ getStringAsync: () => clipboardRead() }));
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
        accessible?: boolean;
        accessibilityElementsHidden?: boolean;
        importantForAccessibility?: string;
        accessibilityActions?: readonly { name: string; label?: string }[];
        accessibilityValue?: { text?: string };
        pointerEvents?: string;
        maxFrameRate?: number;
        maxStreamLongEdge?: number;
        matchRequestSize?: { width: number; height: number };
        onViewportChange?: (event: { nativeEvent: Viewport }) => void;
        onAccessibilityAction?: (event: { nativeEvent: { actionName: string } }) => void;
        onTakeControl?: () => void;
        ref?: RefObject<unknown> | ((node: unknown) => void);
      }) => {
        viewStream = props;
        captured.viewport = props.onViewportChange
          ? (viewport) => props.onViewportChange!({ nativeEvent: viewport })
          : null;
        captured.viewAccessibilityAction = props.onAccessibilityAction
          ? (actionName) => props.onAccessibilityAction!({ nativeEvent: { actionName } })
          : null;
        const ref = props.ref;
        let setRef: ((node: unknown) => void) | undefined;
        if (ref) {
          setRef = attached.get(ref);
          if (!setRef) {
            setRef = (node) => {
              if (node === null) {
                captured.viewDetaches += 1;
                if (typeof ref === "function") ref(null);
                else (ref as RefObject<unknown>).current = null;
                return;
              }
              captured.viewAttaches += 1;
              const view = captured.viewAttaches;
              // The command handle is what the module's imperative ref calls;
              // the id tells which mount a command actually reached.
              const handle = {
                fit: (...args: unknown[]) => {
                  captured.viewCommands.push({ view, command: "fit" });
                  return native.fit(...args);
                },
                fill: (...args: unknown[]) => {
                  captured.viewCommands.push({ view, command: "fill" });
                  return native.fill(...args);
                },
                zoomBy: (...args: unknown[]) => {
                  captured.viewCommands.push({ view, command: "zoomBy" });
                  return native.zoomBy(...args);
                },
              };
              if (typeof ref === "function") ref(handle);
              else (ref as RefObject<unknown>).current = handle;
            };
            attached.set(ref, setRef);
          }
        }
        return (
          <div
            role="img"
            aria-label={props.accessibilityLabel}
            aria-valuetext={props.accessibilityValue?.text}
            aria-hidden={
              props.accessible === false ||
              props.accessibilityElementsHidden === true ||
              props.importantForAccessibility === "no-hide-descendants"
                ? "true"
                : undefined
            }
            data-accessibility-actions={
              props.accessibilityActions ? JSON.stringify(props.accessibilityActions) : undefined
            }
            data-pointer-events={props.pointerEvents ?? "auto"}
            ref={setRef}
          />
        );
      },
    requireOptionalNativeModule: () => ({
      ...native,
      prepareHomeRoute: async () => owner,
      releaseRoute: async () => {},
      beginRouteFocus: () => {
        captured.focusStarts += 1;
        return "fixture-focus";
      },
    }),
  };
});

vi.mock("react-native", () => {
  const touch = ({ clientX: pageX, clientY: pageY }: { clientX: number; clientY: number }) => ({
    nativeEvent: { pageX, pageY, touches: [{ pageX, pageY }] },
  });
  type Responder = (event: ReturnType<typeof touch>) => void;
  const View = ({
    children,
    style,
    pointerEvents,
    className,
    accessibilityRole,
    accessibilityLabel,
    accessibilityElementsHidden,
    importantForAccessibility,
    accessibilityViewIsModal,
    testID,
    onAccessibilityEscape,
    onResponderGrant,
    onResponderMove,
    onResponderRelease,
    onTouchStartCapture,
  }: {
    children?: ReactNode;
    style?: unknown;
    pointerEvents?: string;
    className?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityElementsHidden?: boolean;
    importantForAccessibility?: string;
    accessibilityViewIsModal?: boolean;
    testID?: string;
    onAccessibilityEscape?: () => void;
    onResponderGrant?: Responder;
    onResponderMove?: Responder;
    onResponderRelease?: Responder;
    onTouchStartCapture?: () => void;
  }) => {
    if (onTouchStartCapture) captured.touchCapture = onTouchStartCapture;
    return (
      <div
        role={accessibilityRole}
        data-pointer-events={pointerEvents}
        aria-label={accessibilityLabel}
        aria-hidden={
          accessibilityElementsHidden ||
          importantForAccessibility === "no-hide-descendants" ||
          undefined
        }
        aria-modal={accessibilityViewIsModal || undefined}
        data-testid={testID}
        data-class={className}
        data-important={importantForAccessibility}
        onMouseDown={(event) => onResponderGrant?.(touch(event))}
        onMouseMove={(event) => onResponderMove?.(touch(event))}
        onMouseUp={(event) => onResponderGrant && onResponderRelease?.(touch(event))}
        onClick={(event) => !onResponderGrant && onResponderRelease?.(touch(event))}
        onKeyDown={(event) => {
          if (event.key === "Escape") onAccessibilityEscape?.();
        }}
        style={domStyles.toDom(style) as CSSProperties | undefined}
      >
        {children}
      </div>
    );
  };
  // The stage's floating controls wrapper: the one rect the mounted checks read.
  const AnimatedView = ({ children, style }: { children?: ReactNode; style?: unknown }) => (
    <div data-animated-view style={domStyles.toDom(style) as CSSProperties | undefined}>
      {children}
    </div>
  );
  // The chrome's round buttons shrink through timing; the popover cases never press them.
  class AnimatedValue {
    current: number;
    constructor(initial: number) {
      this.current = initial;
    }
    setValue = (value: number) => {
      this.current = value;
    };
    stopAnimation = () => {};
  }
  return {
    View,
    Animated: {
      createAnimatedComponent: <T,>(component: T) => component,
      View: AnimatedView,
      Value: AnimatedValue,
      timing: (value: AnimatedValue, config: { toValue: number }) => ({
        start: () => value.setValue(config.toValue),
        stop: () => {},
      }),
    },
    Easing: { out: (easing: unknown) => easing, quad: "quad" },
    RefreshControl: () => null,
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
        data-scroll="true"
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
    ActivityIndicator: () => <span data-spinner="true" />,
    Switch: (props: {
      value?: boolean;
      onValueChange?: (value: boolean) => void;
      accessibilityLabel?: string;
    }) => (
      <button
        role="switch"
        aria-checked={props.value}
        aria-label={props.accessibilityLabel}
        onClick={() => props.onValueChange?.(!props.value)}
      />
    ),
    Platform: {
      OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
      get isPad() {
        return environment.isPad;
      },
    },
    // Distinct native tags per control, so a focus restore can be traced back
    // to the control that opened the card; no handle stays no handle.
    findNodeHandle: (node?: { tag?: number } | null) => (node == null ? null : (node.tag ?? 42)),
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => environment.screenReader,
      // Reduce motion is known off here, so zoom commands animate; the lane's
      // own tests pin the unknown default separately.
      isReduceMotionEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: captured.focus,
      announceForAccessibility: captured.announce,
    },
    AppState: { currentState: "active", addEventListener: () => ({ remove() {} }) },
    BackHandler: {
      addEventListener: (_event: string, handler: () => boolean) => {
        captured.back.push(handler);
        return {
          remove: () => {
            const index = captured.back.indexOf(handler);
            if (index >= 0) captured.back.splice(index, 1);
          },
        };
      },
    },
    useWindowDimensions: () => ({
      ...environment.window,
      fontScale: environment.fontScale,
    }),
    Dimensions: {
      get: () => ({ ...environment.window }),
    },
    Pressable: ({
      accessibilityActions,
      accessibilityHint,
      accessibilityLabel,
      accessibilityValue,
      accessibilityRole,
      accessibilityState,
      ref,
      children,
      className,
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
      accessibilityValue?: { text?: string };
      accessibilityRole?: string;
      accessibilityState?: {
        checked?: boolean | "mixed";
        disabled?: boolean;
        expanded?: boolean;
        selected?: boolean;
      };
      ref?: RefObject<unknown>;
      children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
      className?: string;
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
        data-class={className}
        style={domStyles.toDom(style) as CSSProperties | undefined}
        ref={(node) => {
          if (ref)
            ref.current = node && {
              measureInWindow: captured.measure,
              tag: accessibilityLabel === "More options" ? 43 : 42,
            };
          if (node && onPress) captured.presses.set(node, onPress);
          if (node && onLongPress) captured.longPresses.set(node, onLongPress);
          if (node && onAccessibilityAction)
            captured.accessibilityAction.set(node, (actionName) =>
              onAccessibilityAction({ nativeEvent: { actionName } }),
            );
        }}
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        aria-valuetext={accessibilityValue?.text}
        aria-description={accessibilityHint}
        aria-selected={accessibilityState?.selected}
        aria-checked={accessibilityState?.checked}
        aria-disabled={accessibilityState?.disabled}
        aria-expanded={accessibilityState?.expanded}
        disabled={disabled}
        onClick={onPress}
      >
        {typeof children === "function" ? children({ pressed: false }) : children}
      </button>
    ),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = {
    addListener: (
      event: string,
      listener: (event: { preventDefault: () => void; data: { action: unknown } }) => void,
    ) => {
      captured.beforeRemove.push({ event, listener });
      return () => {};
    },
    setOptions: () => {},
  };
  return { useNavigation: () => navigation };
});
// The system bar's items are UIKit bar buttons; here each one draws as a labelled button.
vi.mock("../../components/ui/Toolbar", async () => {
  const { useState } = await import("react");
  // Menu rows are native menu elements, not views; here each one is a labelled
  // button shown after the trigger is pressed, and every submenu stays open so
  // the same row can be pressed.
  const MenuAction = (props: {
    readonly children?: ReactNode;
    readonly disabled?: boolean;
    readonly subtitle?: string;
    readonly isOn?: boolean;
    readonly onPress?: () => void;
  }) => (
    <button
      aria-label={typeof props.children === "string" ? props.children : undefined}
      aria-valuetext={props.subtitle}
      aria-checked={props.isOn === undefined ? undefined : props.isOn === true}
      aria-disabled={props.disabled === true ? "true" : "false"}
      role="menuitem"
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
        readonly onPress?: () => void;
      }) => (
        <button
          aria-label={props.accessibilityLabel}
          disabled={props.disabled}
          onClick={props.onPress}
        />
      ),
      Menu: Object.assign(
        (props: {
          readonly accessibilityLabel?: string;
          readonly title?: string;
          readonly description?: string;
          readonly children?: ReactNode;
        }) => {
          const [open, setOpen] = useState(false);
          return (
            <>
              <button
                aria-label={props.accessibilityLabel ?? props.title}
                aria-valuetext={props.description}
                onClick={() => setOpen(true)}
              />
              {open ? props.children : null}
            </>
          );
        },
        { Action: MenuAction },
      ),
      MenuAction,
      Spacer: () => null,
    }),
  };
});
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));
vi.mock("expo-image", () => ({ Image: () => null }));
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
vi.mock("../../native/NativeLayoutObserver", async () => {
  const { useLayoutEffect } = await import("react");
  return {
    NativeLayoutObserver: ({ onChange }: { onChange: (metrics: unknown) => void }) => {
      useLayoutEffect(() => {
        if (environment.metrics !== null) onChange(environment.metrics);
      }, [onChange]);
      return null;
    },
  };
});
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string; android: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    className,
    accessibilityRole,
  }: {
    children: ReactNode;
    className?: string;
    accessibilityRole?: string;
  }) => (
    <span role={accessibilityRole} data-class={className}>
      {children}
    </span>
  ),
  AppTextInput: ({
    accessibilityLabel,
    onChangeText,
    placeholder,
    value,
  }: {
    accessibilityLabel?: string;
    onChangeText?: (text: string) => void;
    placeholder?: string;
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
  Button: ({
    label,
    onPress,
    disabled,
  }: {
    label: string;
    onPress: () => void;
    disabled?: boolean;
  }) => (
    <button
      aria-label={label}
      disabled={disabled}
      onClick={onPress}
      ref={(node) => {
        if (node) captured.presses.set(node, onPress);
      }}
    >
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: captured.confirm }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    className,
    fallbackClassName,
    role,
    accessibilityLabel,
    onAccessibilityEscape,
    testID,
  }: {
    children: ReactNode;
    style?: unknown;
    className?: string;
    fallbackClassName?: string;
    role?: string;
    accessibilityLabel?: string;
    onAccessibilityEscape?: () => void;
    testID?: string;
  }) => (
    <div
      role={role}
      aria-label={accessibilityLabel}
      data-testid={testID}
      data-class={[fallbackClassName, className].filter(Boolean).join(" ")}
      style={domStyles.toDom(style) as CSSProperties | undefined}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children: ReactNode }) => children,
}));
// The themed list rows read their ripple color through uniwind; its runtime
// needs a native appearance this harness does not mock.
vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({
    children,
    onClose,
    title,
    onAndroidCloseRequest,
  }: {
    children: ReactNode;
    onClose: () => void;
    title?: string;
    onAndroidCloseRequest?: () => void;
  }) => {
    captured.dismiss(onClose);
    return (
      <section role="dialog" aria-label={title}>
        <span data-sheet-title={title}>{title}</span>
        {onAndroidCloseRequest ? (
          <button aria-label="Close" onClick={onAndroidCloseRequest} />
        ) : null}
        {children}
      </section>
    );
  },
}));
vi.mock("./useMirrorKeyboard", () => ({
  useMirrorKeyboard: () => ({
    height: keyboard.visible ? keyboard.height : 0,
    lift: environment.keyboardLift,
    reservedHeight: environment.keyboardReserved ?? (keyboard.visible ? keyboard.height : 0),
  }),
}));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => environment.posture }));

const available: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: true },
};
type PopoverEnvironment = {
  directScreen?: boolean;
  directWindow?: boolean;
  loading?: boolean;
  window?: { width: number; height: number };
  insets?: { top: number; bottom: number; left: number; right: number };
  /** The stage observer's local metrics, e.g. the native right bar's limits. */
  metrics?: (typeof environment)["metrics"];
  /** Platform's form factor; pad unless a case is the iPhone grammar. */
  isPad?: boolean;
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
  /** The Mac's remembered display, passed to the stage for preselection. */
  rememberedDisplayId?: string;
  /**
   * The press key the kept screen state is filed under. Each stage gets its
   * own by default; a recreation case passes the same key twice.
   */
  screenKey?: string;
  /** Opt into the chrome's idle tuck; off keeps the controls up until Hide controls. */
  autoTuckControls?: boolean;
};

let screenKeySequence = 0;

async function openPopover(options: PopoverEnvironment = {}) {
  vi.resetAllMocks();
  clipboardRead.mockResolvedValue("");
  renderCounts.stage = 0;
  renderCounts.topBar = 0;
  renderCounts.popover = 0;
  gatherOnMatch = true;
  environment.manual = false;
  loadState = options.loading ? "loading" : "ready";
  live = false;
  connectCalls = 0;
  owner = "fixture-owner";
  captured.viewport = null;
  captured.viewAttaches = 0;
  captured.viewDetaches = 0;
  captured.viewCommands.length = 0;
  captured.viewAccessibilityAction = null;
  captured.focusStarts = 0;
  captured.beforeRemove = [];
  captured.touchCapture = null;
  keepAwake.activate.mockClear();
  keepAwake.deactivate.mockClear();
  environment.keyboardLift = 0;
  environment.keyboardReserved = null;
  environment.window = options.window ?? { width: 390, height: 844 };
  environment.fontScale = 1;
  environment.insets = options.insets ?? { top: 0, left: 0, right: 0, bottom: 0 };
  environment.metrics = options.metrics ?? null;
  environment.isPad = options.isPad ?? true;
  environment.inputDeck = options.inputDeck ?? null;
  environment.posture = options.posture ?? null;
  environment.routeActive = true;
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
    activeNativeListeners.add(listener);
    return {
      remove: () => {
        activeNativeListeners.delete(listener);
      },
    };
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
  native.setOnlyDisplay.mockResolvedValue(undefined);
  native.sendRouteKey.mockResolvedValue(undefined);
  native.sendRouteText.mockResolvedValue(undefined);
  native.setRouteKeyboard.mockResolvedValue(undefined);
  native.dismissKeyboard.mockResolvedValue(undefined);
  const container = document.createElement("div");
  const root = createRoot(container);
  // Stable prop identities: a rerender must not resubscribe the native session.
  const isRouteActive = () => environment.routeActive;
  // The stage, the session and the zoom handle subscribe independently: track
  // each registration, so one unsubscribe cannot hide two leaked ones.
  const routeInactive = {
    retires: new Set<(reason: MirrorRouteInactive) => void>(),
    mounted: 0,
    unmounted: 0,
  };
  const subscribeToRouteInactive = (retire: (reason: MirrorRouteInactive) => void) => {
    routeInactive.retires.add(retire);
    routeInactive.mounted += 1;
    return () => {
      routeInactive.retires.delete(retire);
      routeInactive.unmounted += 1;
    };
  };
  const onClose = options.onClose ?? (() => {});
  // One press key per stage: a recreation case passes the same key again.
  const screenKey = options.screenKey ?? `fixture-${++screenKeySequence}`;
  // A fresh element every time: the mocks read the mutable environment at render.
  const stage = () => (
    <MirrorStage
      screenKey={screenKey}
      macId="fixture-mac"
      intent={options.directScreen ? "screen" : options.directWindow ? "window" : undefined}
      revision="fixture-revision"
      active={environment.active}
      foreground={environment.foreground}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={onClose}
      rememberedDisplayId={options.rememberedDisplayId}
      inputDeck={environment.inputDeck}
      autoTuckControls={options.autoTuckControls}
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
  const dismissPicker = () =>
    isAndroid
      ? // The native sheet dismisses from its own presentation; the mock
        // delivers that as the onClose it was rendered with.
        act(async () => captured.dismiss.mock.lastCall![0]())
      : act(async () =>
          container.querySelector<HTMLElement>('[data-testid="mirror-display-scrim"]')!.click(),
        );
  /** The open help surface: the iOS card, or Android's native sheet title. */
  const help = () =>
    isAndroid
      ? container.querySelector("[data-sheet-title]")
      : container.querySelector('[data-testid="mirror-help"]');
  /** Android's sheet dismisses from its own presentation; the mock reports onClose. */
  const dismissHelp = () => act(async () => captured.dismiss.mock.lastCall![0]());
  /** The header Close requests dismissal; the presentation then finishes. */
  const closeHelp = async () => {
    if (!isAndroid) {
      await press("Close help");
      return;
    }
    await press("Close");
    await dismissHelp();
  };
  // Share Source owns window switching: open the one surface if it is not up.
  const openWindow = async () => {
    if (!container.querySelector('[aria-label="Share Source"]'))
      await press("Open display options");
  };
  if (options.openDisplay !== false) await press("Open display options");
  return {
    button,
    press,
    longPress,
    dismissPicker,
    help,
    dismissHelp,
    closeHelp,
    openWindow,
    actions,
    accessibilityAction,
    async rerender() {
      await act(async () => root.render(stage()));
    },
    /**
     * The route loses focus. Retires the newest registration, as the old
     * single-slot harness did: the docking policy under test is the stage's.
     */
    async blur() {
      await act(async () => [...routeInactive.retires].at(-1)?.("blur"));
    },
    controls: () => container.querySelector<HTMLElement>('[data-testid="mirror-chrome"]'),
    card: () => container.querySelector<HTMLElement>('[aria-label="Share Source"]'),
    menu: () => container.querySelector<HTMLElement>('[role="menu"]'),
    emit: (sources: Sources) => emit(sources),
    share: (state: ShareState) => share(state),
    emitHostSettings: (settings: HostSettings) => hostSettings(settings),
    slowLink: (slow: boolean) => emitNative("onSlowLinkChanged", { slow }),
    emitViewport(viewport: Viewport) {
      captured.viewport?.(viewport);
    },
    /** A touch anywhere on the stage: observed by the capture, never claimed. */
    touch: () => act(async () => captured.touchCapture?.()),
    toolbars: () => [...container.querySelectorAll<HTMLElement>('[role="toolbar"]')],
    async closeConnection(reason: CloseReason, macId = "fixture-mac") {
      if (macId === "fixture-mac") live = false;
      await act(async () =>
        emitNative("onConnectionStateChanged", {
          phase: "closed",
          reason,
          macId,
        }),
      );
    },
    retryConnection(nextOwner: string) {
      owner = nextOwner;
      return press("Retry");
    },
    retryWindow(nextOwner: string) {
      owner = nextOwner;
      return press("Try again");
    },
    async reconnect(nextOwner: string, sources: Sources) {
      live = false;
      await act(async () =>
        emitNative("onConnectionStateChanged", {
          phase: "closed",
          reason: "cancelled",
          macId: "fixture-mac",
        }),
      );
      owner = nextOwner;
      native.getSources.mockResolvedValue(sources);
      await press("Retry");
      await openWindow();
    },
    container,
    /** Component render counts since this harness opened. */
    renders: () => ({ ...renderCounts }),
    routeInactive,
    callback: (label: string) => captured.presses.get(button(label)!)!,
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

/** Confirm the one open native dialog (Disconnect asks before tearing down). */
const confirmLast = () =>
  act(async () => (captured.confirm.mock.lastCall![0] as { onConfirm: () => void }).onConfirm());

const overlaps = (a: MirrorRect, b: MirrorRect) =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/**
 * A display row by its accessible name: the iOS card appends ", selected" to
 * the active one, while Android's sheet keeps the plain name and marks the
 * choice with the platform's checked state.
 */
const displayButton = (
  ui: Awaited<ReturnType<typeof openPopover>>,
  name: string,
  selected = true,
) => ui.button(isAndroid || !selected ? name : `${name}, selected`);

/** Whether a display row reads as the active choice in its platform's surface. */
const readsSelected = (button: HTMLElement | null) =>
  isAndroid
    ? button?.getAttribute("aria-checked") === "true"
    : button?.getAttribute("aria-selected") === "true";

/** Bring a mounted stage to a live picture and one viewport report. */
async function showPicture(ui: Awaited<ReturnType<typeof openPopover>>, next: Viewport = viewport) {
  await act(async () => ui.emit(screens));
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitViewport(next));
}

// The idle cost of a live Mirror: one native event must cost one render only
// when its state really changed. Counts are per component, not per commit.
it("costs one stage render and no child renders for one unchanged Sources event", async () => {
  await using ui = await openPopover();
  await showPicture(ui);
  const before = ui.renders();
  // Same content, new object: exactly what Android's repeated publication
  // sent before MirrorSession filtered an equal Sources (iOS already did).
  await act(async () => ui.emit({ ...screens }));
  const after = ui.renders();
  // One batched no-op pass: React may render the owner before it bails on an
  // equal updater, but no child re-renders.
  expect({
    stage: after.stage - before.stage,
    topBar: after.topBar - before.topBar,
    popover: after.popover - before.popover,
  }).toEqual({ stage: 1, topBar: 0, popover: 0 });
});

it("costs one stage render for one changed Sources field", async () => {
  await using ui = await openPopover();
  await showPicture(ui);
  const before = ui.renders();
  await act(async () =>
    ui.emit({ ...screens, screen: { ...screens.screen, canControl: !screens.screen.canControl } }),
  );
  const after = ui.renders();
  expect(after.stage - before.stage).toBe(1);
});

it("costs one stage render for one zoom step", async () => {
  await using ui = await openPopover();
  await showPicture(ui);
  const before = ui.renders();
  await act(async () => ui.emitViewport({ ...viewport, zoom: 3 }));
  const stepped = ui.renders();
  expect(stepped.stage - before.stage).toBe(1);
});

/**
 * Bring the stage to an active control grant: the share starts from the
 * Display card, which is what asks the Mac for control, then the viewport.
 */
async function startSharedControl(ui: Awaited<ReturnType<typeof openPopover>>) {
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.dismissPicker();
  await act(async () => ui.share(sharing));
  await act(async () => ui.emit(activeControl));
  await act(async () => ui.emitViewport(viewport));
}

it("starts a share on the auto rule, so a near shape opens filled", async () => {
  // iOS used to pass "fit", so its first frame never took the cover even a sliver away.
  await using ui = await openPopover();
  await startSharedControl(ui);
  expect(viewStream.startAt).toBe("auto");
});

it("keeps the Spaces row at a width where the capsule shortcut cannot fit", async () => {
  // 390 pt: the capsule pane is 358, short of the 705 the shortcut needs with
  // every other control showing. The menu row has its own page and must stay.
  await using ui = await openPopover();
  await startSharedControl(ui);
  await act(async () => ui.emit(spacesControl));
  await ui.press("More options");
  const row = ui.button("Spaces");
  expect(row).not.toBeNull();
  expect(row!.getAttribute("aria-valuetext")).toBe("2 / 3");
});

it("keeps the Spaces row marked while a switch runs with nothing selectable", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await act(async () =>
    ui.emit({
      ...spacesControl,
      screen: { ...spacesControl.screen, canSelectSpaces: false, switchingSpace: "3" },
    }),
  );
  await ui.press("More options");
  const row = ui.button("Spaces");
  expect(row).not.toBeNull();
  expect(row!.getAttribute("aria-valuetext")).toBe("2 / 3");
});

it("hides the Spaces row without the ownership of a live attachment", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await act(async () =>
    ui.emit({
      ...spacesControl,
      screen: { ...spacesControl.screen, spacesOwnership: undefined },
    }),
  );
  await ui.press("More options");
  expect(ui.button("Spaces")).toBeNull();
});

/** The one chrome surface's rect: top bar on iPad/Galaxy, right rail on Duo. */
const chromeRect = ({ style }: HTMLElement) => {
  const width = Number.parseFloat(style.width);
  const y = Number.parseFloat(style.top);
  return {
    x: style.left
      ? Number.parseFloat(style.left)
      : environment.window.width - Number.parseFloat(style.right) - width,
    y,
    width,
    height:
      style.maxHeight || style.height
        ? Number.parseFloat(style.maxHeight || style.height)
        : environment.window.height - y - Number.parseFloat(style.bottom),
  };
};

it("waits for both saved choices before spending a direct screen start", async () => {
  await using ui = await openPopover({ openDisplay: false, directScreen: true, loading: true });
  expect(native.shareRoute).not.toHaveBeenCalled();
  environment.manual = true;
  loadState = "ready";
  await ui.rerender();
  const pair = { maxFrameRate: 30, maxStreamLongEdge: 3840 };
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    ...pair,
  });
  await act(async () => ui.share({ phase: "starting", target: "screen" }));
  expect(viewStream).toMatchObject(pair);
  await ui.press("More options");
  expect(ui.menu()!.textContent).toContain("Device resolution");
  expect(ui.menu()!.textContent).toContain("Device frame rate");
  loadState = "loading";
  await ui.rerender();
  expect(viewStream).not.toHaveProperty("maxFrameRate");
  expect(viewStream).not.toHaveProperty("maxStreamLongEdge");
  expect(native.shareRoute).toHaveBeenCalledOnce();
});

it("reports a failed preference load and never replays the failed press", async () => {
  await using ui = await openPopover({ openDisplay: false, directScreen: true, loading: true });
  loadState = "failed";
  await ui.rerender();
  expect(ui.container.textContent).toContain("Couldn't load settings.");
  expect(retryLoad).toHaveBeenCalledOnce();
  loadState = "ready";
  await ui.rerender();
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("answers a Windows press in window terms when the Mac offers no window picker", async () => {
  await using ui = await openPopover({ openDisplay: false, directWindow: true });
  await act(async () =>
    ui.emit({
      screen: { offered: true, canControl: false, displays: [] },
      window: { offered: false },
    }),
  );
  expect(ui.container.textContent).toContain("The Mac isn’t offering a window right now.");
  // The mirror sentence is not repeated under the window problem.
  expect(ui.container.textContent).not.toContain("The Mac is not offering a mirror right now.");
  // The screen list stays reachable as the named fallback, never as the only answer.
  expect(ui.button("Display")).not.toBeNull();
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("keeps the window close line until Try again and ignores both old callbacks afterward", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const ended = { phase: "ended", reason: "windowClosed", endedOwner: owner } as const;
  const finish = () => {
    ui.share(ended);
    emitNative("onConnectionStateChanged", {
      ...ended,
      phase: "closed",
      macId: "fixture-mac",
    });
  };
  live = false;
  await act(async () => finish());
  expect(ui.container.textContent).toContain("The shared window closed.");
  expect(ui.button("Try again")).not.toBeNull();
  await ui.retryWindow("replacement");
  await act(async () => {
    ui.share({ phase: "sharing", target: "screen", picture: { width: 800, height: 600 } });
    finish();
    ui.share({ phase: "ended", reason: "windowClosed" });
  });
  expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
  expect(ui.container.textContent).not.toContain("The shared window closed.");
});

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

it("keeps Back through a connecting state with no chrome, and it pops without ending the owner", async () => {
  const pops: string[] = [];
  // The route's real Back is goBack: the stage's removal guard runs first and
  // only an unprevented removal actually pops.
  const onClose = () => {
    const removal = { preventDefault: vi.fn(), data: { action: { type: "POP" } } };
    for (const entry of captured.beforeRemove) {
      if (entry.event === "beforeRemove") entry.listener(removal);
    }
    if (removal.preventDefault.mock.calls.length === 0) pops.push("popped");
  };
  await using ui = await openPopover({ openDisplay: false, onClose });
  // A connect in flight: this route owns the link but cannot act on it, so no
  // rail is drawn and the status panel is the whole surface.
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "connecting",
      macId: "fixture-mac",
      owner,
    }),
  );
  expect(ui.container.textContent).toContain("Connecting to the Mac…");
  expect(ui.toolbars()).toHaveLength(0);
  // iOS disables swipe-back on this route, so the panel must keep the exit.
  expect(ui.button("Back")).not.toBeNull();
  await ui.press("Back");
  // The pop goes through quietly: a connecting link is non-actionable, so the
  // guard neither confirms a Disconnect nor ends the owner it belongs to.
  expect(pops).toEqual(["popped"]);
  expect(captured.confirm).not.toHaveBeenCalled();
  expect(native.disconnectRoute).not.toHaveBeenCalled();
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
});

it("keeps a terminal close terminal: one manual Retry, no retry claim", async () => {
  await using ui = await openPopover();
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "closed",
      macId: "fixture-mac",
      reason: "networkLost",
    }),
  );
  expect(ui.container.textContent).toContain("Can’t reach this Mac");
  expect(ui.container.textContent).not.toContain("Reconnecting");
  expect(ui.button("Retry")).not.toBeNull();
});

it("treats a close without a retry phase as a plain close", async () => {
  await using ui = await openPopover();
  // Native only retries in the reconnecting phase; a close is terminal.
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

it("leaves through a retry that changes the link under Disconnect, with no toast or recovery", async () => {
  const onClose = vi.fn();
  await using ui = await openPopover({ openDisplay: false, onClose });
  const stop = Promise.withResolvers<void>();
  const disconnect = Promise.withResolvers<void>();
  native.stopSharingRoute.mockReturnValueOnce(stop.promise);
  native.disconnectRoute.mockReturnValueOnce(disconnect.promise);
  // The confirmation captures the token, then the link drops into a retry.
  await ui.press("Disconnect");
  await act(async () =>
    emitNative("onConnectionStateChanged", {
      phase: "reconnecting",
      macId: "fixture-mac",
      attempt: 2,
    }),
  );
  await confirmLast();
  expect(native.stopSharingRoute).toHaveBeenCalledTimes(1);
  // The retry gives up while the teardown is still awaiting: the leaving
  // route must not paint a recovery for that close.
  await ui.closeConnection("networkLost");
  expect(ui.container.textContent).not.toContain("Can’t reach this Mac");
  expect(ui.container.textContent).not.toContain("The connection changed. Nothing was sent.");
  await act(async () => {
    stop.resolve();
    disconnect.resolve();
  });
  expect(native.disconnectRoute).toHaveBeenCalledTimes(1);
  expect(onClose).toHaveBeenCalledTimes(1);
  expect(ui.container.textContent).not.toContain("Can’t reach this Mac");
});

it("still reports a native failure during Disconnect", async () => {
  const onClose = vi.fn();
  await using ui = await openPopover({ openDisplay: false, onClose });
  native.stopSharingRoute.mockRejectedValueOnce({ code: "notConnected", message: "raw text" });
  await ui.press("Disconnect");
  await confirmLast();
  expect(ui.container.textContent).toContain("Not connected to this Mac.");
  expect(ui.container.textContent).not.toContain("raw text");
  expect(onClose).not.toHaveBeenCalled();
  expect(native.disconnectRoute).not.toHaveBeenCalled();
});

it("keeps Display and Input on the rail without repeating them in More", async () => {
  await using ui = await openPopover({
    window: { width: 951, height: 669 },
    isPad: false,
    posture: { orientation: "vertical", bent: true, rect: { x: 471, y: 0, width: 8, height: 669 } },
  });
  await startSharedControl(ui);
  expect(ui.button("Open display options")).not.toBeNull();
  expect(ui.button("Switch to Trackpad")).not.toBeNull();
  await ui.press("More options");
  expect(ui.button("Display")).toBeNull();
  expect(ui.menu()!.textContent).not.toContain("Direct Touch");
  expect(ui.button("Fill screen")).not.toBeNull();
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
    maxFrameRate: 0,
    maxStreamLongEdge: 0,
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
  expect(ui.button("Open display options")?.getAttribute("aria-valuetext")).toBe("Studio");
  expect(picture()).toBe("Mac screen, Studio");
  expect(readsSelected(displayButton(ui, "Studio"))).toBe(true);
  expect(ui.container.textContent).toContain("Switching to 1. Desk…");
  expect(ui.button("Renamed")?.disabled).toBe(true);
  await act(async () => frame.resolve());
  expect(ui.button("Open display options")?.getAttribute("aria-valuetext")).toBe("1. Desk");
  expect(picture()).toBe("Mac screen, 1. Desk");
  await ui.press("Open display options");
  expect(readsSelected(displayButton(ui, "Renamed"))).toBe(true);
  expect(ui.container.textContent).not.toContain("Switching to");
});

it("keeps the key row off a live window share even with an armed control grant", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  await ui.dismissPicker();
  await ui.openWindow();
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
  };
  await act(async () => ui.emit(windowControl));
  await ui.press("Open display options");
  // A window is single-window input: no key row, unlike a whole-display grant.
  expect(ui.button("Escape key")).toBeNull();
  expect(ui.button("Return key")).toBeNull();
  expect(native.sendRouteKey).not.toHaveBeenCalled();
  // A Mac takeback on a window share asks nothing: only a whole display
  // controls by default, and a window has no control until its grant is armed.
  native.requestRouteControl.mockClear();
  await act(async () =>
    ui.emit({
      ...windowControl,
      screen: { ...windowControl.screen, controlState: "available" },
    }),
  );
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("marks the shared window as Showing on the Window card's current row", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  await ui.dismissPicker();
  await ui.openWindow();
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
  await ui.openWindow();
  const row = ui.button("Fixture — Approved sample, Showing");
  expect(row).not.toBeNull();
  expect(row!.textContent).toContain("Showing");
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

it("keeps the update line and its Display notice up through a foreground interruption", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await act(async () => ui.share({ ...sharing, displayId: "a" }));
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, currentDisplayId: "a" } }),
  );
  native.stopRouteControl.mockRejectedValueOnce({ code: "busy", message: "raw" });
  const notice = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
  await ui.press("Open display options");
  await ui.press("Match this device");
  await ui.dismissPicker();
  expect(notice()?.textContent).toBe("The Mac is busy.");
  try {
    // Control Centre / the notification panel: the scene is inactive, but the
    // update line is a sheet, so its sentence stays.
    environment.active = false;
    environment.foreground = true;
    await ui.rerender();
    expect(notice()?.textContent).toBe("The Mac is busy.");

    // An open Display card keeps the same actionLine as its notice.
    environment.active = true;
    await ui.rerender();
    await ui.press("Open display options");
    expect(ui.card()?.textContent).toContain("The Mac is busy.");
    environment.active = false;
    await ui.rerender();
    expect(ui.card()?.textContent).toContain("The Mac is busy.");

    // A real background still hides it.
    environment.foreground = false;
    await ui.rerender();
    expect(notice()).toBeNull();
  } finally {
    environment.active = true;
    environment.foreground = true;
  }
});

it("keeps the start title over a spent error when the scene goes inactive", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    await startSharedControl(ui);
    await act(async () => ui.share({ ...sharing, displayId: "a" }));
    await act(async () =>
      ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, currentDisplayId: "a" } }),
    );
    native.stopRouteControl.mockRejectedValueOnce({ code: "busy", message: "raw" });
    const notice = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    await ui.press("Open display options");
    await ui.press("Match this device");
    await ui.dismissPicker();
    expect(notice()?.textContent).toBe("The Mac is busy.");
    // The error has had its say.
    await act(async () => vi.advanceTimersByTimeAsync(16000));
    expect(notice()).toBeNull();
    // A new start is in flight: its own title owns the line again.
    await act(async () => ui.share({ phase: "starting", target: "screen" }));
    const startTitle = notice()?.textContent;
    expect(startTitle).toBeTruthy();
    expect(startTitle).not.toBe("The Mac is busy.");
    try {
      // Going inactive must not bring the spent error back over that title.
      environment.active = false;
      environment.foreground = true;
      await ui.rerender();
      expect(notice()?.textContent).toBe(startTitle);
    } finally {
      environment.active = true;
      environment.foreground = true;
    }
  } finally {
    vi.useRealTimers();
  }
});

it("keeps the App Windows sheet up through a foreground interruption", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  await ui.dismissPicker();
  await ui.openWindow();
  const sheet = () => ui.container.querySelector('[aria-label="Share Source"]');
  expect(sheet()).not.toBeNull();
  try {
    // Control Centre / the notification panel: the scene is inactive but the
    // sheet is not a gesture, so it keeps the same list.
    environment.active = false;
    environment.foreground = true;
    await ui.rerender();
    expect(sheet()).not.toBeNull();

    environment.active = true;
    await ui.rerender();
    expect(sheet()).not.toBeNull();

    // A real background still dismisses it.
    environment.active = false;
    environment.foreground = false;
    await ui.rerender();
    expect(sheet()).toBeNull();
  } finally {
    environment.active = true;
    environment.foreground = true;
  }
});

/**
 * The screen stays on only for a live, in-front Mirror, and only for ten
 * minutes past the last touch: the stage holds its own tag, drops it at the
 * limit, re-holds on the next touch, and lets go when the share or the front
 * goes away.
 */
it("holds the screen awake for a live in-front Mirror, re-armed by a touch", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    // A mounted route that is still connecting holds nothing.
    expect(keepAwake.activate).not.toHaveBeenCalled();

    await showPicture(ui);
    expect(keepAwake.activate).toHaveBeenCalledTimes(1);
    expect(keepAwake.activate).toHaveBeenLastCalledWith(MIRROR_KEEP_AWAKE_TAG);

    // Ten idle minutes let the phone sleep; the touch surface stays mounted.
    await act(async () => {
      await vi.advanceTimersByTimeAsync(MIRROR_KEEP_AWAKE_IDLE_MS);
    });
    expect(keepAwake.deactivate).toHaveBeenCalledTimes(1);
    expect(keepAwake.deactivate).toHaveBeenLastCalledWith(MIRROR_KEEP_AWAKE_TAG);

    // The next touch holds it awake again, one timer re-armed, no new hold yet.
    await ui.touch();
    expect(keepAwake.activate).toHaveBeenCalledTimes(2);
    await ui.touch();
    expect(keepAwake.activate).toHaveBeenCalledTimes(2);

    // Losing the front releases at once...
    environment.active = false;
    await ui.rerender();
    expect(keepAwake.deactivate).toHaveBeenCalledTimes(2);
    environment.active = true;
    await ui.rerender();
    expect(keepAwake.activate).toHaveBeenCalledTimes(3);

    // ...and so does the share ending.
    await act(async () => ui.share({ phase: "ended", reason: "stopped" }));
    expect(keepAwake.deactivate).toHaveBeenCalledTimes(3);
    expect(keepAwake.deactivate).toHaveBeenLastCalledWith(MIRROR_KEEP_AWAKE_TAG);
  } finally {
    vi.useRealTimers();
  }
});

/**
 * Fold cover -> inner -> cover during a live share: the picture resizes in
 * place (a rehost withdraws control), geometry follows each display, and the
 * session stays one. A route blur then rehosts once, dropping stale answers.
 */
it("holds one session and one picture across a Fold cover -> inner -> cover switch", async () => {
  const cover = { width: 360, height: 840 };
  const inner = { width: 712, height: 844 };
  const crease = {
    orientation: "vertical",
    bent: true,
    rect: { x: 356, y: 0, width: 24, height: 844 },
  } as const;

  await using ui = await openPopover({ window: cover });
  await startSharedControl(ui);

  const picture = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  const nativeView = () => ui.container.querySelector<HTMLElement>('[role="img"]')!;
  const pictureRect = (): MirrorRect => {
    const style = picture().style;
    return {
      x: Number.parseFloat(style.left || "0"),
      y: Number.parseFloat(style.top || "0"),
      width: Number.parseFloat(style.width || "0"),
      height: Number.parseFloat(style.height || "0"),
    };
  };
  /** Every planned rectangle is real and stays in the window. The rail is a
   * hard exclusion; a Fill picture may run under the top strip, which draws no
   * background, but only when it reaches the glass edge. */
  const expectGeometry = (window: { width: number; height: number }) => {
    const rect = pictureRect();
    expect(rect.x).toBeGreaterThanOrEqual(0);
    expect(rect.y).toBeGreaterThanOrEqual(0);
    expect(rect.width).toBeGreaterThan(0);
    expect(rect.height).toBeGreaterThan(0);
    expect(rect.x + rect.width).toBeLessThanOrEqual(window.width);
    expect(rect.y + rect.height).toBeLessThanOrEqual(window.height);
    const chrome = chromeRect(ui.controls()!);
    const rail = chrome.height > chrome.width;
    if (rail || rect.y > 0) expect(overlaps(rect, chrome)).toBe(false);
    return rect;
  };
  /** Exactly one native picture is live: one attach more than detach, one img. */
  const expectOneLiveView = () => {
    expect(captured.viewAttaches - captured.viewDetaches).toBe(1);
    expect(ui.container.querySelectorAll('[role="img"]')).toHaveLength(1);
  };

  const listeners = native.addListener.mock.calls.length;
  const subscriptions = ui.routeInactive.mounted;
  // Cover display, share live: one view, one attempt, one route focus.
  expect(expectGeometry(cover).width).toBe(cover.width);
  expectOneLiveView();
  expect(captured.viewAttaches).toBe(1);
  expect(connectCalls).toBe(1);
  expect(captured.focusStarts).toBe(1);
  expect(native.endRouteFocus).not.toHaveBeenCalled();

  // A press captured on the cover render, held past the unfold.
  const coverAction = captured.viewAccessibilityAction!;

  // Unfold: the picture resizes in place - never rehosted - and every band
  // follows the inner display.
  environment.window = inner;
  environment.posture = crease;
  await ui.rerender();
  const innerRect = expectGeometry(inner);
  // An upright inner display keeps the horizontal strip on iOS too, but the
  // picture keeps one page of the fold: past the crease on the bent Galaxy,
  // the wider side on iOS. It never spans the crease.
  expect(innerRect.width).toBe(isAndroid ? inner.width - 388 : crease.rect.x - 8);
  expectOneLiveView();
  expect(captured.viewAttaches).toBe(1);
  expect(connectCalls).toBe(1);
  expect(native.addListener).toHaveBeenCalledTimes(listeners);
  expect(ui.routeInactive.mounted).toBe(subscriptions);
  expect(native.endRouteFocus).not.toHaveBeenCalled();

  // The hinge is real geometry: the Display card stays on its side of the
  // crease instead of keeping the cover's full-window bounds. Android's
  // native sheet is not anchored at all, which is the point: it stays
  // presented across the posture change.
  await ui.press("Open display options");
  expect(ui.card()).not.toBeNull();
  if (!isAndroid) {
    const card = ui.card()!;
    const cardX = Number.parseFloat(card.style.left || "0");
    const cardWidth = Number.parseFloat(card.style.width || "0");
    expect(cardWidth).toBeGreaterThan(0);
    expect(cardX + cardWidth).toBeLessThanOrEqual(crease.rect.x);
  }
  await ui.dismissPicker();

  // Native answers the resize with the new pane. The zoom press captured on
  // the cover render is stale now and must not reach the resized picture. A
  // cover this close keeps Fill on every display, so no fold picks again here.
  const innerViewport: Viewport = {
    ...closeCover,
    zoom: 3,
    pane: { width: inner.width, height: 784 },
  };
  await act(async () => captured.viewport!(innerViewport));
  expect(nativeView().getAttribute("aria-valuetext")).toBe("300%");
  await act(async () => coverAction("zoomIn"));
  expect(native.zoomBy).not.toHaveBeenCalled();

  // The same press from the current render runs, on the same first view.
  native.zoomBy.mockResolvedValue({ ...innerViewport, zoom: 6 });
  await act(async () => captured.viewAccessibilityAction!("zoomIn"));
  expect(native.zoomBy).toHaveBeenCalledTimes(1);
  expect(captured.viewCommands).toEqual([{ view: 1, command: "zoomBy" }]);

  // Fold back to the cover: the picture follows the smaller window again,
  // still the one view and the one session.
  environment.window = cover;
  environment.posture = null;
  await ui.rerender();
  expect(expectGeometry(cover).width).toBe(cover.width);
  expectOneLiveView();
  expect(captured.viewAttaches).toBe(1);
  expect(connectCalls).toBe(1);

  // The route loses focus: exactly one rehost - the old picture detaches and
  // one successor attaches - with no second attempt or route focus.
  const retiredViewport = captured.viewport!;
  const retiredAction = captured.viewAccessibilityAction!;
  await ui.blur();
  expect(captured.viewAttaches).toBe(2);
  expect(captured.viewDetaches).toBe(1);
  expectOneLiveView();
  expect(connectCalls).toBe(1);
  expect(captured.focusStarts).toBe(1);
  expect(native.addListener).toHaveBeenCalledTimes(listeners);
  expect(ui.routeInactive.mounted).toBe(subscriptions);
  expect(native.endRouteFocus).not.toHaveBeenCalled();

  // The retired view's late answers are dropped, not applied to its successor.
  await act(async () => retiredViewport({ ...closeCover, zoom: 7 }));
  await act(async () => retiredAction("zoomIn"));
  expect(native.zoomBy).toHaveBeenCalledTimes(1);
  const rehosted: Viewport = {
    ...closeCover,
    zoom: 4,
    pane: { width: cover.width, height: 784 },
  };
  await act(async () => captured.viewport!(rehosted));
  expect(nativeView().getAttribute("aria-valuetext")).toBe("400%");
  // The successor takes its own command; the retired handle took none.
  native.zoomBy.mockResolvedValue({ ...rehosted, zoom: 8 });
  await act(async () => captured.viewAccessibilityAction!("zoomIn"));
  expect(captured.viewCommands).toEqual([
    { view: 1, command: "zoomBy" },
    { view: 2, command: "zoomBy" },
  ]);
});

// The Galaxy keeps the mode across a fold; iOS still picks again.
it.skipIf(isAndroid)("picks Fit or Fill from the settled pane, not an in-between one", async () => {
  const cover = { width: 360, height: 840 };
  const inner = { width: 712, height: 844 };
  await using ui = await openPopover({ window: cover });
  await startSharedControl(ui);
  // Filled on the cover, where the crop is small.
  await act(async () =>
    ui.emitViewport({ ...closeCover, zoom: 1.1, pane: { width: 360, height: 700 } }),
  );
  expect(native.fit).not.toHaveBeenCalled();
  vi.useFakeTimers();
  try {
    environment.window = inner;
    environment.posture = {
      orientation: "vertical",
      bent: true,
      rect: { x: 356, y: 0, width: 24, height: 844 },
    };
    await ui.rerender();

    // The first pane after the size class flips is still moving. Its tiny crop would
    // pick Fill if it were read, leaving the destination letterboxed.
    await act(async () =>
      ui.emitViewport({
        ...viewport,
        zoom: 1.05,
        coverZoom: 1.05,
        maxZoom: 5.25,
        pane: { width: 600, height: 700 },
      }),
    );
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_RECHOICE_SETTLE_MS - 1));
    expect(native.fill).not.toHaveBeenCalled();
    expect(native.fit).not.toHaveBeenCalled();

    // The pane stops changing. It crops far more, so the same rule picks Fit.
    const settled: Viewport = {
      ...viewport,
      zoom: 1.9,
      coverZoom: 1.9,
      maxZoom: 9.5,
      pane: { width: 712, height: 700 },
    };
    const fitted: Viewport = {
      ...settled,
      zoom: 1,
      isFit: true,
      isCover: false,
      fitAvailable: false,
    };
    native.fit.mockResolvedValue(fitted);
    await act(async () => ui.emitViewport(settled));
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_RECHOICE_SETTLE_MS));
    expect(native.fill).not.toHaveBeenCalled();
    expect(native.fit).toHaveBeenCalledOnce();
    // A later layout cannot cancel it short: the re-choice never animates.
    expect(native.fit).toHaveBeenCalledWith({ animated: false });

    // Later reports on the same display leave the choice alone.
    await act(async () =>
      ui.emitViewport({ ...fitted, zoom: 2, isFit: false, fitAvailable: true }),
    );
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_RECHOICE_SETTLE_MS));
    expect(native.fit).toHaveBeenCalledOnce();

    // Folding back finds a small crop again and fills.
    environment.window = cover;
    environment.posture = null;
    await ui.rerender();
    const small: Viewport = {
      ...fitted,
      coverZoom: 1.1,
      maxZoom: 5.5,
      pane: { width: 360, height: 700 },
    };
    native.fill.mockResolvedValue({ ...small, zoom: 1.1, isFit: false, isCover: true });
    await act(async () => ui.emitViewport(small));
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_RECHOICE_SETTLE_MS));
    expect(native.fill).toHaveBeenCalledOnce();
    expect(native.fill).toHaveBeenCalledWith({ animated: false });
    expect(captured.viewCommands).toEqual([
      { view: 1, command: "fit" },
      { view: 1, command: "fill" },
    ]);
  } finally {
    vi.useRealTimers();
  }
});

it.skipIf(!isAndroid)("a fold keeps Fill and re-applies it to the new pane", async () => {
  const cover = { width: 360, height: 840 };
  const inner = { width: 712, height: 844 };
  const crease = {
    orientation: "vertical" as const,
    bent: true,
    rect: { x: 356, y: 0, width: 24, height: 844 },
  };
  await using ui = await openPopover({ window: cover });
  await startSharedControl(ui);
  // Filled on the cover.
  await act(async () => ui.emitViewport({ ...closeCover, pane: { width: 360, height: 700 } }));
  vi.useFakeTimers();
  try {
    environment.window = inner;
    environment.posture = crease;
    await ui.rerender();
    // The new pane reports a fit, as a regrown view would. The person's Fill
    // is kept and applied to this pane, not replaced by the auto rule.
    const settled = {
      ...viewport,
      zoom: 1,
      isFit: true,
      isCover: false,
      fitAvailable: false,
      pane: { width: 712, height: 700 },
    };
    native.fill.mockResolvedValue({ ...settled, zoom: 1.9, isFit: false, isCover: true });
    await act(async () => ui.emitViewport(settled));
    await act(async () => vi.advanceTimersByTimeAsync(MIRROR_RECHOICE_SETTLE_MS));
    expect(native.fit).not.toHaveBeenCalled();
    expect(native.fill).toHaveBeenCalledOnce();
    expect(native.fill).toHaveBeenCalledWith({ animated: false });
    // Fill resolves the cover from the committed pane: no scale crosses the bridge.
    expect(native.fill.mock.calls[0]).toHaveLength(1);
    // The same session is kept: a fold is not a new dial.
    expect(connectCalls).toBe(1);
  } finally {
    vi.useRealTimers();
  }
});

it.skipIf(!isAndroid)("a fold keeps Trackpad and the keyboard", async () => {
  const cover = { width: 360, height: 840 };
  const inner = { width: 712, height: 844 };
  const crease = {
    orientation: "vertical" as const,
    bent: true,
    rect: { x: 356, y: 0, width: 24, height: 844 },
  };
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({ window: cover });
    await startSharedControl(ui);
    native.setRouteInputMode.mockResolvedValue({
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    });
    await ui.press("Switch to Trackpad");
    expect(ui.button("Switch to Direct Touch")).not.toBeNull();
    await ui.rerender();
    expect(ui.button("Hide keyboard")).not.toBeNull();

    environment.window = inner;
    environment.posture = crease;
    await ui.rerender();
    expect(ui.button("Switch to Direct Touch")).not.toBeNull();
    expect(ui.button("Hide keyboard")).not.toBeNull();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it.skipIf(!isAndroid)("a recreated screen restores Fill, Trackpad and the keyboard", async () => {
  const key = "fixture-recreation";
  {
    const first = await openPopover({ screenKey: key });
    await startSharedControl(first);
    native.setRouteInputMode.mockResolvedValue({
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    });
    await first.press("Switch to Trackpad");
    expect(first.button("Switch to Direct Touch")).not.toBeNull();
    keyboard.visible = true;
    keyboard.height = 300;
    await first.rerender();
    expect(first.button("Hide keyboard")).not.toBeNull();
    await first[Symbol.asyncDispose]();
  }
  // The recreation dropped the IME; the native session and the kept record stay.
  keyboard.visible = false;
  keyboard.height = 0;
  try {
    const second = await openPopover({ screenKey: key });
    const touchpad = {
      mode: "touchpad",
      requested: "touchpad",
      available: ["directTouch", "touchpad"],
    };
    native.setRouteInputMode.mockResolvedValue(touchpad);
    await startSharedControl(second);
    // The kept Fill is the switch's mode on the recreated screen.
    await second.press("More options");
    expect(second.button("Fill screen")?.getAttribute("aria-checked")).toBe("true");
    expect(native.setRouteInputMode).toHaveBeenCalledWith(
      "fixture-owner",
      "fixture-focus",
      "touchpad",
      activeControl.screen.controlRevision,
    );
    // The IME is asked back on the new presentation, and the toggle says
    // Hide once it returns.
    expect(native.setRouteKeyboard).toHaveBeenCalledWith(
      "fixture-owner",
      "fixture-focus",
      true,
      activeControl.screen.controlRevision,
    );
    keyboard.visible = true;
    keyboard.height = 300;
    await second.rerender();
    expect(second.button("Hide keyboard")).not.toBeNull();
    await second[Symbol.asyncDispose]();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it.skipIf(!isAndroid)(
  "a second recreation before the IME returns still asks for the keyboard",
  async () => {
    const key = "fixture-recreation-twice";
    // A screen with the keyboard up files it under the press key.
    {
      const first = await openPopover({ screenKey: key });
      await startSharedControl(first);
      keyboard.visible = true;
      keyboard.height = 300;
      await first.rerender();
      expect(first.button("Hide keyboard")).not.toBeNull();
      await first[Symbol.asyncDispose]();
    }
    // The recreation dropped the IME, and a second one comes before it returns.
    keyboard.visible = false;
    keyboard.height = 0;
    {
      const second = await openPopover({ screenKey: key });
      await startSharedControl(second);
      await second[Symbol.asyncDispose]();
    }
    try {
      const third = await openPopover({ screenKey: key });
      await startSharedControl(third);
      expect(native.setRouteKeyboard).toHaveBeenCalledWith(
        "fixture-owner",
        "fixture-focus",
        true,
        activeControl.screen.controlRevision,
      );
      await third[Symbol.asyncDispose]();
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
    }
  },
);

it("withdraws the active grant before switching displays after a stream resize", async () => {
  const window = { width: 951, height: 669 };
  const insets = { top: 0, bottom: 34, left: 0, right: 84 };
  await using ui = await openPopover({
    window,
    insets,
    isPad: false,
    openDisplay: false,
    metrics: {
      ...window,
      hasHinge: true,
      horizontalSizeClass: "compact",
      verticalBarEdge: "right",
      safeArea: insets,
      reservedRegions: [],
    },
  });
  const screen = {
    ...activeControl.screen,
    currentDisplayId: "a",
    displays: [
      { id: "a", name: "Studio" },
      { id: "match", name: "Match this device" },
    ],
  };
  await act(async () => ui.emit(screens));
  await ui.press("Open display options");
  await ui.press("Studio");
  await ui.dismissPicker();
  native.shareRoute.mockClear();
  await act(async () => ui.share({ ...sharing, picture: { width: 1280, height: 720 } }));
  await act(async () => ui.emit({ ...activeControl, screen }));
  await act(async () => ui.share({ ...sharing, picture: { width: 5120, height: 2880 } }));
  expect(native.requestRouteControl).not.toHaveBeenCalled();
  const withdrawal = Promise.withResolvers<void>();
  native.stopRouteControl.mockReturnValueOnce(withdrawal.promise);
  await ui.press("Open display options");
  await ui.press("Match this device");
  expect(native.stopRouteControl).toHaveBeenCalledExactlyOnceWith(
    "fixture-owner",
    "fixture-focus",
    screen.controlRevision,
  );
  expect(native.shareRoute).not.toHaveBeenCalled();
  await act(async () => {
    ui.emit({
      ...activeControl,
      screen: {
        ...screen,
        controlState: "available",
        controlRevision: "22222222-2222-4222-8222-222222222222",
      },
    });
    withdrawal.resolve();
  });
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "screen",
    maxFrameRate: 0,
    maxStreamLongEdge: 0,
    displayId: "match",
  });
  expect(ui.card()).toBeNull();
  expect(ui.button("Open display options")).not.toBeNull();
});

it("keeps the prior picture on rejection and admits a fresh selection", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  native.shareRoute.mockRejectedValueOnce({ code: "notOffered", message: "raw" });
  await ui.press("2. Desk");
  expect(ui.card()!.textContent).toContain("The Mac is not offering a mirror right now.");
  expect(ui.container.textContent).not.toContain("raw");
  expect(displayButton(ui, "Studio")?.disabled).toBe(false);
  await ui.press("1. Desk");
  expect(ui.card()).toBeNull();
  await ui.press("Open display options");
  expect(displayButton(ui, "1. Desk")?.disabled).toBe(false);
});

it("shows the Mac's own note when it refused with one", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  native.shareRoute.mockRejectedValueOnce({
    code: "notOfferedNote",
    message: "The video encoder stopped. Choose Full Screen Mirror to try again.",
  });
  await ui.press("2. Desk");
  expect(ui.card()!.textContent).toContain(
    "The video encoder stopped. Choose Full Screen Mirror to try again.",
  );
  // The iOS card is always dark, so its notice stays white; the Android sheet
  // follows the theme.
  const alert = ui.card()!.querySelector('[role="alert"]');
  expect(alert?.getAttribute("data-class")).toContain(isAndroid ? "text-foreground" : "text-white");
  expect(displayButton(ui, "Studio")?.disabled).toBe(false);
});

const requestWindow = "Share an App Window…";
const waiting = "Looking for open Mac windows…";
const macOffer: Sources = {
  screen: { offered: true, canControl: false, displays: [] },
  window: { offered: false, devicePicker: true },
};
const pending: Sources = {
  screen: { offered: false, canControl: false, displays: [] },
  window: { offered: false },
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

it("names a slow connection without moving the picture or taking a touch", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.share(sharing));
  const label = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-slow-link"]');
  const place = () => {
    const at: string[] = [];
    let node = ui.container.querySelector<HTMLElement>('[role="img"]');
    for (; node !== null && node !== ui.container; node = node.parentElement)
      at.push(node.style.cssText);
    return at;
  };
  const before = place();
  await act(async () => ui.slowLink(true));
  expect(label()?.textContent).toBe("Slow connection. The picture may lag.");
  expect(label()?.dataset.pointerEvents).toBe("none");
  expect(place()).toEqual(before);
  await act(async () => ui.slowLink(false));
  expect(label()).toBeNull();
});

it("shows each shared-window wait over the picture and clears it when the window moves", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.share(approved));
  const notice = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
  const reasons = [
    ["minimized", "The window is minimized on the Mac."],
    ["otherSpace", "The window is on another Space on the Mac."],
    ["appHidden", "Fixture is hidden on the Mac."],
  ] as const;
  for (const [wait, sentence] of reasons) {
    await act(async () => ui.emit({ ...screens, window: { offered: true, wait } }));
    expect(notice()?.textContent).toBe(sentence);
    expect(notice()?.textContent).not.toBe(wait);
    expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
  }

  // The window moving again publishes no wait: its note leaves the picture.
  await act(async () => ui.emit({ ...screens, window: { offered: true } }));
  expect(notice()).toBeNull();

  // Cleared means cleared for the speaker too: the same wait speaks again.
  await act(async () => ui.emit({ ...screens, window: { offered: true, wait: "minimized" } }));
  expect(notice()?.textContent).toBe("The window is minimized on the Mac.");
  const said = (sentence: string) =>
    captured.announce.mock.calls.filter(([text]) => text === sentence);
  expect(said("The window is minimized on the Mac.")).toHaveLength(2);
  expect(said("The window is on another Space on the Mac.")).toHaveLength(1);
  expect(said("Fixture is hidden on the Mac.")).toHaveLength(1);
});

it("ends the window wait on a Screen Recording refusal and clears it on disconnect", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(macOffer));
  await ui.dismissPicker();
  await ui.openWindow();
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  await act(async () => {
    ui.emit({ ...pending, deniedPermission: "screenRecording" });
    ui.share({ phase: "none" });
    frame.reject({ code: "notOffered" });
  });
  expect(ui.container.textContent).toContain("Allow Screen Recording on your Mac");
  expect(ui.container.textContent).not.toContain(waiting);
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
  await ui.closeConnection("timeout");
  expect(ui.container.textContent).not.toContain("Allow Screen Recording");
  expect(ui.button("Retry")).not.toBeNull();
});

it("says once that another device has control, and takes it from the picture only", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    const held = (controlHold: "taken" | "stopped"): Sources => ({
      ...screens,
      screen: { ...screens.screen, canControl: false, controlHold },
    });
    const line = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    const actionNames = () => viewStream.accessibilityActions?.map((entry) => entry.name) ?? [];
    const taken = "Another device is using this Mac. Tap to take control.";
    const stopped = "Control is off on your Mac. Choose Allow Control there.";
    await startSharedControl(ui);
    await act(async () => ui.emit(held("taken")));
    expect(line()).toBeNull();
    await act(async () => vi.advanceTimersByTimeAsync(1_000));
    expect(line()?.textContent).toBe(taken);
    expect(line()?.dataset.pointerEvents).toBe("none");
    expect(actionNames()).toContain("takeControl");

    // A touch that only closes an open panel is not a claim.
    await ui.press("Open display options");
    await act(async () => viewStream.onTakeControl!());
    expect(native.takeRouteControl).not.toHaveBeenCalled();
    await ui.press("Open display options");
    await act(async () => viewStream.onTakeControl!());
    expect(native.takeRouteControl).toHaveBeenCalledExactlyOnceWith(
      "fixture-owner",
      "fixture-focus",
    );
    await act(async () => vi.advanceTimersByTimeAsync(1_000));
    await act(async () => captured.viewAccessibilityAction!("takeControl"));
    expect(native.takeRouteControl).toHaveBeenCalledTimes(2);

    await act(async () => ui.emit(held("stopped")));
    await act(async () => vi.advanceTimersByTimeAsync(1_000));
    expect(line()?.textContent).toBe(stopped);
    expect(actionNames()).not.toContain("takeControl");
    await act(async () => ui.emit(screens));
    expect(line()).toBeNull();
    for (const text of [taken, stopped])
      expect(captured.announce.mock.calls.filter(([said]) => said === text)).toHaveLength(1);
  } finally {
    vi.useRealTimers();
  }
});

it("settles the other-device line into a chip on the bar", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    const held = (controlHold: "taken" | "stopped"): Sources => ({
      ...screens,
      screen: { ...screens.screen, canControl: false, controlHold },
    });
    const banner = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    const chip = () =>
      ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice-chip"]');
    const taken = "Another device is using this Mac. Tap to take control.";
    await startSharedControl(ui);
    await act(async () => ui.emit(held("taken")));
    await act(async () => vi.advanceTimersByTimeAsync(1_000));
    expect(banner()?.textContent).toBe(taken);
    expect(chip()).toBeNull();
    // The banner starts at the top of the stream, never the bottom.
    expect(Number.parseFloat(banner()!.style.top)).toBeLessThan(844 / 2);

    await act(async () => vi.advanceTimersByTimeAsync(4_000));
    expect(banner()).toBeNull();
    expect(chip()?.textContent).toBe("Another device has control");
    expect(Number.parseFloat(chip()!.style.top)).toBeLessThan(844 / 2);
  } finally {
    vi.useRealTimers();
  }
});

it("settles the stopped control line into its own chip", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    const held = (controlHold: "taken" | "stopped"): Sources => ({
      ...screens,
      screen: { ...screens.screen, canControl: false, controlHold },
    });
    const banner = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    const chip = () =>
      ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice-chip"]');
    const stopped = "Control is off on your Mac. Choose Allow Control there.";
    await startSharedControl(ui);
    await act(async () => ui.emit(held("stopped")));
    await act(async () => vi.advanceTimersByTimeAsync(1_000));
    expect(banner()?.textContent).toBe(stopped);
    await act(async () => vi.advanceTimersByTimeAsync(4_000));
    expect(banner()).toBeNull();
    expect(chip()?.textContent).toBe("Control is off");
  } finally {
    vi.useRealTimers();
  }
});

it("names Accessibility on the picture and in Display without requesting control", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => {
    ui.share(sharing);
    ui.emit({ ...screens, deniedPermission: "accessibility" });
  });
  expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
  const line = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
  expect(line()?.textContent).toContain("Allow Accessibility on your Mac");
  expect(line()?.dataset.pointerEvents).toBe("none");
  await ui.press("Open display options");
  expect(ui.card()?.textContent).toContain("Allow Accessibility on your Mac");
  await act(async () => ui.emit(screens));
  expect(line()).toBeNull();
  expect(ui.card()?.textContent).not.toContain("Allow Accessibility");
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("chooses one exact window on the paired device and waits for its own visible picture", async () => {
  await using ui = await openPopover();
  expect(ui.button(requestWindow)).toBeNull();
  await act(async () => ui.emit(macOffer));
  expect(ui.button("Start screen mirror")).not.toBeNull();
  await ui.dismissPicker();
  await ui.openWindow();
  const frame = Promise.withResolvers<void>();
  native.shareRoute.mockReturnValueOnce(frame.promise);
  await ui.press(requestWindow);
  expect(native.shareRoute).toHaveBeenCalledExactlyOnceWith("fixture-owner", "fixture-focus", {
    target: "macWindow",
  });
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
  expect(ui.button("Open display options")?.getAttribute("aria-valuetext")).toBe("Fixture");
  expect(ui.container.querySelector('[role="img"]')?.getAttribute("aria-label")).toBe(
    "Mac window, Fixture — Approved sample",
  );
  await act(async () => lateCancel());
  expect(native.stopSharingRoute).not.toHaveBeenCalled();
  await ui.openWindow();
  expect(ui.container.textContent).toContain("Fixture — Approved sample");
  expect(ui.button(requestWindow)).toBeNull();
  expect(ui.button("Start screen mirror")).toBeNull();
  await act(async () => ui.share({ phase: "ended", reason: "windowClosed", endedOwner: owner }));
  expect(ui.container.innerHTML).not.toContain("Approved sample");
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
  expect(ui.container.textContent).toContain("No window to share");
  expect(ui.container.textContent).toContain("The Mac isn’t offering a window right now.");
});

const offerWith = (phase: WindowOffer["phase"], choices: WindowOffer["choices"] = []): Sources => ({
  ...pending,
  window: {
    offered: false,
    offer: {
      offerId: `offer-${phase}-${choices.length}`,
      phase,
      catalog: "running",
      page: 0,
      pageCount: 1,
      choices,
    },
  },
});

/** The full-screen chooser, held open by a start that never settles. */
async function openWindowChooser() {
  const ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit(macOffer));
  await ui.openWindow();
  native.shareRoute.mockReturnValueOnce(new Promise(() => {}));
  await ui.press(requestWindow);
  await act(async () => {
    ui.emit(pending);
    ui.share({ phase: "starting", target: "window" });
  });
  const chooserSpinner = () =>
    ui.container.querySelector('[data-testid="mirror-window-chooser"] [data-spinner="true"]');
  return {
    ui,
    chooserSpinner,
    async [Symbol.asyncDispose]() {
      await ui[Symbol.asyncDispose]();
    },
  };
}

it("keeps the chooser spinning only while the window list is pending", async () => {
  await using chooser = await openWindowChooser();
  const { ui, chooserSpinner } = chooser;
  expect(ui.container.textContent).toContain(waiting);
  expect(chooserSpinner()).not.toBeNull();
  await act(async () => ui.emit(offerWith("pending")));
  expect(ui.container.textContent).toContain(waiting);
  expect(chooserSpinner()).not.toBeNull();
});

it("names a denied window list in the chooser and stops the spinner", async () => {
  await using chooser = await openWindowChooser();
  const { ui, chooserSpinner } = chooser;
  await act(async () => ui.emit(offerWith("denied")));
  expect(ui.container.textContent).toContain("The Mac did not allow window sharing.");
  expect(ui.container.textContent).not.toContain(waiting);
  expect(chooserSpinner()).toBeNull();
});

it("names a ready empty window list in the chooser and stops the spinner", async () => {
  await using chooser = await openWindowChooser();
  const { ui, chooserSpinner } = chooser;
  await act(async () => ui.emit(offerWith("ready")));
  expect(ui.container.textContent).toContain("No open windows on your Mac");
  expect(ui.container.textContent).not.toContain(waiting);
  expect(chooserSpinner()).toBeNull();
});

it("lists a ready offer in the chooser without a spinner", async () => {
  await using chooser = await openWindowChooser();
  const { ui, chooserSpinner } = chooser;
  await act(async () => ui.emit(choiceOffer));
  expect(ui.container.textContent).toContain("Choose a window");
  expect(ui.button("Fixture, Draft")).not.toBeNull();
  expect(chooserSpinner()).toBeNull();
});

it("names a closed window list in the chooser instead of spinning forever", async () => {
  await using chooser = await openWindowChooser();
  const { ui, chooserSpinner } = chooser;
  await act(async () => ui.emit(offerWith("denied")));
  await act(async () => ui.emit({ ...pending, window: { offered: false } }));
  expect(ui.container.textContent).toContain("The window list closed.");
  expect(ui.container.textContent).not.toContain(waiting);
  expect(chooserSpinner()).toBeNull();
});

it("rejects invalid offers and fences a cancelled start and late ACK across a fresh View", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await ui.openWindow();
  for (const window of [
    { offered: false },
    { offered: false, devicePicker: 1 },
    { offered: true, devicePicker: true },
  ]) {
    await act(async () => ui.emit({ ...macOffer, window } as Sources));
    expect(ui.button(requestWindow)).toBeNull();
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
  await confirmLast();
  expect(native.stopSharingRoute).toHaveBeenLastCalledWith("last-owner");
  expect(native.disconnectRoute).toHaveBeenCalledExactlyOnceWith("last-owner");
  await act(async () => last.resolve());
  expect(ui.container.querySelector('[role="img"]')).toBeNull();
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

/** A Fill whose crop is small: the auto rule keeps it on any display. */
const closeCover: Viewport = { ...viewport, coverZoom: 1.1, maxZoom: 5.5 };

const activeControl: Sources = {
  ...screens,
  window: { offered: false },
  screen: {
    ...screens.screen,
    controlState: "active",
    controlRevision: "11111111-1111-4111-8111-111111111111",
    controlKeyboard: false,
  },
};

/** An active grant the Mac also marked for desktop switching, with its row data. */
const spacesControl: Sources = {
  ...activeControl,
  screen: {
    ...activeControl.screen,
    spaces: {
      revision: "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f",
      current: "2",
      ids: ["1", "2", "3"],
      consentSwitch: 1,
    },
    canSelectSpaces: true,
    spacesOwnership: "own-fixture",
  },
};

const matchDisplay = { id: "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231", name: "Match this device" };
const matchedControl: Sources = {
  ...activeControl,
  screen: {
    ...activeControl.screen,
    displays: [...screens.screen.displays, matchDisplay],
    currentDisplayId: matchDisplay.id,
    onlyDisplay: false,
  },
};

it("gathers once on an authorized Match and respects Mac window restoration", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.dismissPicker();
  await act(async () => ui.share({ ...sharing, displayId: "a" }));
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, currentDisplayId: "a" } }),
  );
  expect(native.setOnlyDisplay).not.toHaveBeenCalled();
  native.stopRouteControl.mockImplementationOnce(async () => {
    ui.emit({
      ...matchedControl,
      screen: {
        ...matchedControl.screen,
        currentDisplayId: "a",
        controlState: "available",
        controlRevision: "22222222-2222-4222-8222-222222222222",
      },
    });
  });
  await ui.press("Open display options");
  await ui.press("Match this device");
  expect(native.shareRoute).toHaveBeenLastCalledWith("fixture-owner", "fixture-focus", {
    target: "screen",
    maxFrameRate: 0,
    maxStreamLongEdge: 0,
    displayId: matchDisplay.id,
  });
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  expect(native.setOnlyDisplay).not.toHaveBeenCalled();
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).toHaveBeenCalledExactlyOnceWith(
    "fixture-owner",
    "fixture-focus",
    matchedControl.screen.controlRevision,
    true,
  );
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, onlyDisplay: true } }),
  );
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).toHaveBeenCalledTimes(1);
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

it("keeps Match multi-display when gathering is off and still allows a manual gather", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit(screens));
  await ui.press("More options");
  await ui.press("Gather windows on Match");
  await ui.rerender();
  expect(ui.button("Gather windows on Match")?.getAttribute("aria-checked")).toBe("false");
  await act(async () =>
    ui.emit({ ...screens, screen: { ...screens.screen, displays: [matchDisplay] } }),
  );
  await ui.press("Open display options");
  await ui.press("Match this device");
  await ui.dismissPicker();
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).not.toHaveBeenCalled();
  await ui.press("Open display options");
  expect(ui.button("Use only this display")?.getAttribute("aria-description")).toBe(
    "Move Mac windows here until you disconnect or use your Mac.",
  );
  await ui.press("Use only this display");
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, onlyDisplay: true } }),
  );
  await ui.press("Open display options");
  expect(ui.button("Restore Mac windows")?.getAttribute("aria-description")).toBe(
    "Return windows to their original displays.",
  );
  await ui.press("Restore Mac windows");
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay.mock.calls.map((call) => call[3])).toEqual([true, false]);
});

it("re-applies the saved Match default after a reconnect", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.dismissPicker();
  await act(async () => ui.share({ ...sharing, displayId: "a" }));
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, currentDisplayId: "a" } }),
  );
  await ui.press("Open display options");
  await ui.press("Match this device");
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).toHaveBeenCalledTimes(1);

  // A reconnect is a new attachment: the saved default applies again.
  await ui.closeConnection("cancelled");
  native.getSources.mockResolvedValue(matchedControl);
  await ui.retryConnection("fresh-owner");
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).toHaveBeenCalledTimes(2);
});

it("keeps an explicit Match opt-out across a reconnect", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () =>
    ui.emit({ ...screens, screen: { ...screens.screen, displays: [matchDisplay] } }),
  );
  await ui.press("Open display options");
  await ui.press("Match this device");
  await ui.dismissPicker();
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  await act(async () => ui.emit(matchedControl));
  await act(async () =>
    ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, onlyDisplay: true } }),
  );
  await ui.press("Open display options");
  await ui.press("Restore Mac windows");
  expect(native.setOnlyDisplay).toHaveBeenLastCalledWith(
    "fixture-owner",
    "fixture-focus",
    matchedControl.screen.controlRevision,
    false,
  );

  // The explicit restore is the user's answer; a reconnect must not undo it.
  await ui.closeConnection("cancelled");
  native.getSources.mockResolvedValue(matchedControl);
  await ui.retryConnection("fresh-owner");
  await act(async () => ui.share({ ...sharing, displayId: matchDisplay.id }));
  await act(async () => ui.emit(matchedControl));
  expect(native.setOnlyDisplay).toHaveBeenCalledTimes(2);
});

/**
 * A fresh stage under the current keyboard state: the drawn picture rectangle
 * beside the resting size the native view was given.
 */
async function measureMatchRequest(options: PopoverEnvironment = {}) {
  await using ui = await openPopover(options);
  await showPicture(ui);
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  return {
    drawn: {
      width: Number.parseFloat(picture.style.width),
      height: Number.parseFloat(picture.style.height),
    },
    requested: viewStream.matchRequestSize,
  };
}

it("sizes Match from the resting slot, never the IME-squeezed picture", async () => {
  const window = { width: 390, height: 844 };
  const rested = await measureMatchRequest({ window });
  expect(rested.requested).toEqual(rested.drawn);
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    const squeezed = await measureMatchRequest({ window });
    // Input stays bounded to the drawn picture...
    expect(squeezed.drawn.height).toBeLessThan(rested.drawn.height);
    // ...while the virtual display keeps the resting shape.
    expect(squeezed.requested).toEqual(rested.requested);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it.skipIf(isAndroid)(
  "asks Match for the picture beside the Duo rail, never the bottom floater",
  async () => {
    const window = { width: 951, height: 669 };
    const insets = { top: 0, bottom: 34, left: 0, right: 84 };
    const options: PopoverEnvironment = {
      window,
      insets,
      isPad: false,
      metrics: {
        ...window,
        hasHinge: true,
        horizontalSizeClass: "compact",
        verticalBarEdge: "right",
        safeArea: insets,
        reservedRegions: [],
      },
    };
    // The bar floats over the picture, so Match asks for the whole window:
    // its display takes the Duo's shape with no bands and no crop.
    const wholeWindow = {
      width: window.width,
      height: window.height,
    };
    expect((await measureMatchRequest(options)).requested).toEqual(wholeWindow);
    keyboard.visible = true;
    keyboard.height = 336;
    try {
      expect((await measureMatchRequest(options)).requested).toEqual(wholeWindow);
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
    }
  },
);

it.skipIf(isAndroid)(
  "shares Match from the one Share Source control, never a second rail button",
  async () => {
    const window = { width: 951, height: 669 };
    const insets = { top: 0, bottom: 34, left: 0, right: 84 };
    await using ui = await openPopover({
      window,
      insets,
      isPad: false,
      metrics: {
        ...window,
        hasHinge: true,
        horizontalSizeClass: "compact",
        verticalBarEdge: "right",
        safeArea: insets,
        reservedRegions: [],
      },
    });
    const withMatch: Sources = {
      ...activeControl,
      screen: {
        ...activeControl.screen,
        displays: [...activeControl.screen.displays, matchDisplay],
      },
    };
    await act(async () =>
      ui.emit({ ...screens, screen: { ...screens.screen, displays: withMatch.screen.displays } }),
    );
    await ui.press("Studio");
    await ui.dismissPicker();
    await act(async () => ui.share({ ...sharing, displayId: "a" }));
    await act(async () =>
      ui.emit({ ...withMatch, screen: { ...withMatch.screen, currentDisplayId: "a" } }),
    );
    await act(async () => ui.emitViewport(viewport));
    await ui.rerender();
    // Match is one row inside Share Source, never a second rail glyph.
    expect(ui.container.querySelectorAll('[aria-label="Match this device"]')).toHaveLength(0);
    await ui.press("Open display options");
    // The stream resize withdraws the grant for a moment: the Mac answers with
    // an available control while the Match switch runs.
    native.stopRouteControl.mockImplementationOnce(async () => {
      ui.emit({
        ...withMatch,
        screen: {
          ...withMatch.screen,
          currentDisplayId: "a",
          controlState: "available",
          controlRevision: "22222222-2222-4222-8222-222222222222",
        },
      });
    });
    await ui.press("Match this device");
    expect(native.shareRoute).toHaveBeenLastCalledWith(
      "fixture-owner",
      "fixture-focus",
      expect.objectContaining({ target: "screen", displayId: matchDisplay.id }),
    );
  },
);

it("keeps the bar controls while the Display picker is open and idle", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover();
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await ui.dismissPicker();
    await act(async () => ui.share(sharing));
    await act(async () => ui.emit(activeControl));
    await act(async () => ui.emitViewport(viewport));
    expect(ui.button("Show keyboard")).not.toBeNull();
    // The Fit/Fill switch is a Scaling menu row now, not a bar chip.
    expect(ui.button("Fit screen")).toBeNull();
    // Opening the Display picker never hides or collapses the bar (spec §4).
    await ui.press("Open display options");
    expect(ui.card()).not.toBeNull();
    expect(ui.button("Show keyboard")).not.toBeNull();
    // A docked bar does not tuck on idle.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps the bar docked while typing, past the idle timeout and a blur", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    await ui.dismissPicker();
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Open display options")).not.toBeNull();
    await ui.blur();
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Open display options")).not.toBeNull();
    // Docked, not tucked: no handle replaces the bar.
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    environment.screenReader = true;
    keyboard.visible = false;
    keyboard.height = 0;
    vi.useRealTimers();
  }
});

it("tucks the top bar on idle and brings it back from the reveal handle", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({ openDisplay: false, autoTuckControls: true });
    await showPicture(ui);
    expect(ui.button("Open display options")).not.toBeNull();
    // Full screen: after the idle wait the bar and its controls are gone.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Open display options")).toBeNull();
    const handle = ui.button("Show controls");
    expect(handle).not.toBeNull();
    // The reveal handle is the way back; the interface returns on a press.
    await ui.press("Show controls");
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("gives the whole window to the picture when tucked in the top-bar grammar and restores a fresh wait", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  const window = { width: 1180, height: 820 };
  try {
    await using ui = await openPopover({
      openDisplay: false,
      autoTuckControls: true,
      window,
      insets: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    await showPicture(ui);
    const pictureRect = (): MirrorRect => {
      const style = ui.container.querySelector<HTMLElement>(
        '[data-testid="mirror-picture"]',
      )!.style;
      return {
        x: Number.parseFloat(style.left || "0"),
        y: Number.parseFloat(style.top || "0"),
        width: Number.parseFloat(style.width || "0"),
        height: Number.parseFloat(style.height || "0"),
      };
    };
    const full = { x: 0, y: 0, width: window.width, height: window.height };
    const reserved = pictureRect();
    // The Android overlay grammar lets the picture span the window even while
    // the controls show; the iOS top-bar grammar gives the bar its inset.
    if (!isAndroid) {
      expect(reserved.y).toBeGreaterThan(0);
      expect(reserved.height).toBeLessThan(window.height);
    }
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.toolbars()).toHaveLength(1);
    expect(ui.button("Show controls")).toBeNull();

    await act(async () => vi.advanceTimersByTime(4_000));
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.button("Show keyboard")).toBeNull();
    expect(ui.toolbars()).toHaveLength(0);
    // The tucked rail reserves nothing: the picture itself takes the window.
    expect(pictureRect()).toEqual(full);
    const handle = ui.button("Show controls");
    expect(handle).not.toBeNull();
    expect(handle!.getAttribute("role")).toBe("button");
    expect(handle!.getAttribute("aria-description")).toBe("Brings the Mirror controls back");

    await ui.press("Show controls");
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show keyboard")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    expect(pictureRect()).toEqual(reserved);

    // A reveal press starts a full fresh idle wait; the previous deadline is gone.
    await act(async () => vi.advanceTimersByTime(3_999));
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    await act(async () => vi.advanceTimersByTime(1));
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.button("Show controls")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("drops the tuck and brings the reserved top bar back when an unavailable source unmounts the picture", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({
      openDisplay: false,
      autoTuckControls: true,
      window: { width: 1180, height: 820 },
      insets: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    await showPicture(ui);
    await act(async () => vi.advanceTimersByTime(4_000));
    expect(ui.button("Show controls")).not.toBeNull();
    expect(ui.button("Open display options")).toBeNull();

    await act(async () => ui.emit({ ...activeControl, unavailable: "macLocked" }));
    // mountPicture is part of the tuck gate: no reveal handle may sit over
    // the recovery panel once the native picture is gone.
    expect(ui.container.querySelector('[role="img"]')).toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.toolbars()).toHaveLength(1);
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps the picture mounted through an inactive scene while tucked and returns the bar instead of the handle", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  const window = { width: 1180, height: 820 };
  try {
    await using ui = await openPopover({
      openDisplay: false,
      autoTuckControls: true,
      window,
      insets: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    await showPicture(ui);
    const pictureRect = (): MirrorRect => {
      const style = ui.container.querySelector<HTMLElement>(
        '[data-testid="mirror-picture"]',
      )!.style;
      return {
        x: Number.parseFloat(style.left || "0"),
        y: Number.parseFloat(style.top || "0"),
        width: Number.parseFloat(style.width || "0"),
        height: Number.parseFloat(style.height || "0"),
      };
    };
    const reserved = pictureRect();
    await act(async () => vi.advanceTimersByTime(4_000));
    expect(pictureRect()).toEqual({ x: 0, y: 0, width: window.width, height: window.height });
    expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
    expect(ui.button("Show controls")).not.toBeNull();

    environment.active = false;
    await ui.rerender();
    expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.toolbars()).toHaveLength(0);

    environment.active = true;
    await ui.rerender();
    expect(ui.container.querySelector('[role="img"]')).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    expect(ui.button("Open display options")).not.toBeNull();
    expect(pictureRect()).toEqual(reserved);
    await act(async () => vi.advanceTimersByTime(3_999));
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    await act(async () => vi.advanceTimersByTime(1));
    expect(ui.button("Open display options")).toBeNull();
    expect(ui.button("Show controls")).not.toBeNull();
    expect(pictureRect()).toEqual({ x: 0, y: 0, width: window.width, height: window.height });
  } finally {
    environment.active = true;
    environment.foreground = true;
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("keeps the top bar while Help is open and idle", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({ openDisplay: false, autoTuckControls: true });
    await showPicture(ui);
    await ui.press("Gestures and help");
    expect(ui.help()).not.toBeNull();
    // Help holds the bar exactly like the other anchored surfaces.
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Gestures and help")).not.toBeNull();
    expect(ui.help()).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
    await ui.closeHelp();
    await act(async () => vi.advanceTimersByTime(5_000));
    expect(ui.button("Show controls")).not.toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

it("fills the flat-open Duo inner display beside the system bar", async () => {
  const window = { width: 1350, height: 900 };
  const insets = { top: 32, bottom: 20, left: 0, right: 0 };
  await using ui = await openPopover({
    window,
    insets,
    metrics: {
      ...window,
      hasHinge: true,
      horizontalSizeClass: "regular",
      verticalBarEdge: "right",
      // The system bar's column is the stage's own right safe inset.
      safeArea: { ...insets, right: 56 },
      reservedRegions: [],
    },
    posture: {
      orientation: "vertical",
      bent: false,
      rect: { x: 671, y: 0, width: 8, height: 900 },
    },
  });
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await ui.dismissPicker();
  await act(async () => ui.share(sharing));
  await act(async () => ui.emitViewport(viewport));
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  const pictureRect = {
    x: Number.parseFloat(picture.style.left || "0"),
    y: Number.parseFloat(picture.style.top || "0"),
    width: Number.parseFloat(picture.style.width || "0"),
    height: Number.parseFloat(picture.style.height || "0"),
  };
  if (isAndroid) {
    // The Duo grammar is iOS-only (spec §2.1): the same window under the
    // Android transform is the Galaxy grammar - one top bar, full-width picture.
    expect(chromeRect(ui.controls()!)).toEqual({ x: 0, y: 32, width: 1350, height: 56 });
    expect(pictureRect).toEqual({ x: 0, y: 92, width: 1350, height: 728 });
  } else {
    // UIKit draws the bar, so the stage draws no control column of its own. Fill runs
    // under the floating bar to every edge, across the flat crease.
    expect(ui.controls()).toBeNull();
    expect(pictureRect).toEqual({ x: 0, y: 0, width: 1350, height: 900 });
  }
});

it.skipIf(isAndroid)("fills a book-posture Duo to the glass under its top strip", async () => {
  const window = { width: 673, height: 841 };
  const insets = { top: 32, bottom: 20, left: 20, right: 20 };
  await using ui = await openPopover({
    window,
    insets,
    isPad: false,
    metrics: {
      ...window,
      hasHinge: true,
      horizontalSizeClass: "compact",
      verticalBarEdge: "none",
      safeArea: insets,
      reservedRegions: [],
    },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 336, y: 0, width: 8, height: 841 },
    },
  });
  await showPicture(ui);
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  // Upright the Duo keeps the top strip, but it draws no background, so Fill
  // reaches the status glass under it: the side safe area and the bottom band
  // are picture too, instead of a letterbox around them. The fold stays out:
  // the picture keeps its page and ends before the band.
  const filled = {
    x: Number.parseFloat(picture.style.left || "0"),
    y: Number.parseFloat(picture.style.top || "0"),
    width: Number.parseFloat(picture.style.width || "0"),
    height: Number.parseFloat(picture.style.height || "0"),
  };
  expect(filled).toEqual({ x: 0, y: 0, width: 328, height: 841 });
  expect(filled.x + filled.width).toBeLessThanOrEqual(336);
});

it.skipIf(isAndroid)("fills the 13-inch iPad's glass under the top strip", async () => {
  // Issue 81's acceptance: landscape iPad, Fill on, the strip showing. The
  // picture runs from the strip's bottom to the bottom edge of the glass,
  // so the Mac's Dock touches it and the menu bar shows under the strip.
  const window = { width: 1366, height: 1024 };
  const insets = { top: 24, bottom: 20, left: 0, right: 0 };
  await using ui = await openPopover({ window, insets, isPad: true });
  await showPicture(ui);
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  expect({
    x: Number.parseFloat(picture.style.left || "0"),
    y: Number.parseFloat(picture.style.top || "0"),
    width: Number.parseFloat(picture.style.width || "0"),
    height: Number.parseFloat(picture.style.height || "0"),
  }).toEqual({ x: 0, y: 84, width: 1366, height: 1024 - 84 });
});

it.skipIf(isAndroid)("fills the side glass beside the top strip", async () => {
  // A landscape iPhone has horizontal safe insets. Fill beside the horizontal
  // strip takes them too, so no black column sits beside the Mac picture.
  const window = { width: 844, height: 390 };
  const insets = { top: 0, bottom: 21, left: 47, right: 47 };
  await using ui = await openPopover({ window, insets, isPad: false });
  await showPicture(ui);
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  expect({
    x: Number.parseFloat(picture.style.left || "0"),
    y: Number.parseFloat(picture.style.top || "0"),
    width: Number.parseFloat(picture.style.width || "0"),
    height: Number.parseFloat(picture.style.height || "0"),
  }).toEqual({ x: 0, y: 60, width: 844, height: 390 - 60 });
});

it("keeps the Display card on its side of a book fold", async () => {
  // A realistic book fold on iOS: 673 wide, the crease at 336-343, 32/20 insets.
  // An upright Duo keeps the horizontal strip, so the card's side comes from
  // the layout's book posture, not from a rail.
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
  const controlsRect = chromeRect(controls!);
  // The top bar in both platform grammars: no right rail upright, and it keeps
  // to one page of the fold.
  expect(controlsRect.width).toBe(328);
  expect(controlsRect.x).toBe(0);
  // The iOS card is the surface that still respects the fold: it stays inside
  // the layout's chosen side, so the crease is never crossed. Android's native
  // sheet is a modal presentation, not a card placed on one side.
  if (!isAndroid) {
    const x = Number.parseFloat(card!.style.left || "0");
    const width = Number.parseFloat(card!.style.width || "0");
    expect(width).toBeGreaterThan(0);
    expect(x + width <= 336).toBe(true);
  } else {
    // The native sheet has no side of the crease to keep: it presents the
    // list (the Mac offers no displays here, so the default action shows).
    expect(card!.textContent).toContain("Start screen mirror");
  }
});

it("anchors the Display picker under the top bar, not the old rail origin", async () => {
  // Android has no anchored picker: its list is a native sheet. This pins the
  // iOS card's slot.
  if (isAndroid) return;
  keyboard.visible = true;
  keyboard.height = 200;
  try {
    await using ui = await openPopover({
      window: { width: 393, height: 852 },
      insets: { top: 0, bottom: 34, left: 0, right: 0 },
    });
    await act(async () => ui.emit(screens));
    await ui.press("Studio");
    await act(async () => ui.share(sharing));
    await act(async () => ui.emitViewport({ ...viewport, zoom: 1, isFit: true }));
    if (ui.card() === null) await ui.press("Open display options");
    const bar = ui.controls()!;
    const card = ui.card()!;
    const barRect = chromeRect(bar);
    const cardRect = {
      x: Number.parseFloat(card.style.left),
      y: Number.parseFloat(card.style.top),
      width: Number.parseFloat(card.style.width),
      height: Number.parseFloat(card.style.maxHeight),
    };
    // The card opens below the bar (one 8 pt gap), not at a capsule origin.
    expect(cardRect.y).toBe(barRect.y + barRect.height + 8);
    expect(overlaps(cardRect, barRect)).toBe(false);
    expect(cardRect.y + cardRect.height).toBeLessThanOrEqual(852 - 200);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("draws the Display picker as an anchored menu, never a centered modal", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await ui.press("Open display options");
  const card = ui.card()!;
  if (isAndroid) {
    // The Galaxy gets T3's native sheet: the platform's own modal dialog,
    // with no hand-anchored menu card left underneath it, and the screen
    // choices are one labelled radio group.
    expect(card.getAttribute("role")).toBe("dialog");
    expect(ui.container.querySelector('[role="menu"]')).toBeNull();
    expect(card.querySelector('[role="radiogroup"]')).not.toBeNull();
    return;
  }
  // A dropdown anchored under its trigger: menu semantics, no modal dialog.
  expect(card.getAttribute("role")).toBe("menu");
  expect(ui.container.querySelector('section[role="dialog"]')).toBeNull();
  expect(ui.container.querySelector('[aria-modal="true"]')).toBeNull();
});

it("lists each Mac screen with a checkmark on the active one", async () => {
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  await ui.press("Studio");
  await act(async () => ui.share(sharing));
  const active = displayButton(ui, "Studio");
  expect(active).not.toBeNull();
  expect(readsSelected(active)).toBe(true);
  expect(active!.querySelector('[data-symbol="checkmark"]')).not.toBeNull();
  const inactive = ui.button("1. Desk");
  expect(inactive).not.toBeNull();
  expect(readsSelected(inactive)).toBe(false);
  expect(inactive!.querySelector('[data-symbol="checkmark"]')).toBeNull();
});

it("marks native's current display while sharing, never the remembered pick", async () => {
  await using ui = await openPopover({ rememberedDisplayId: "a" });
  await act(async () => ui.emit(screens));
  // Before sharing, the remembered display is only a preselection.
  expect(readsSelected(displayButton(ui, "Studio"))).toBe(true);
  await act(async () => ui.share(sharing));
  await act(async () =>
    ui.emit({ ...screens, screen: { ...screens.screen, currentDisplayId: "b" } }),
  );
  // Native shares B: the remembered A must not stay marked as the active row.
  expect(readsSelected(displayButton(ui, "1. Desk"))).toBe(true);
  expect(readsSelected(displayButton(ui, "Studio"))).toBe(false);
});

it("preselects the remembered display without sharing on open", async () => {
  await using ui = await openPopover({ rememberedDisplayId: "b" });
  await act(async () =>
    ui.emit({
      ...available,
      screen: {
        ...available.screen,
        displays: [
          { id: "a", name: "Studio" },
          { id: "b", name: "Desk" },
        ],
      },
    }),
  );
  expect(readsSelected(displayButton(ui, "Desk"))).toBe(true);
  expect(displayButton(ui, "Desk")?.textContent).toContain("Last used");
  // The sheet announces the remembered pick through the row's hint; the card
  // carries it as the accessibility value.
  if (isAndroid) {
    expect(displayButton(ui, "Desk")?.getAttribute("aria-description")).toBe("Last used");
  }
  expect(readsSelected(displayButton(ui, "Studio"))).toBe(false);
  // Preselection is paint only: opening the card shares nothing.
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("states the one-at-a-time display rule only when the Mac offers displays", async () => {
  const note = "One display at a time. Choosing another replaces the current share.";
  await using ui = await openPopover();
  await act(async () => ui.emit(screens));
  expect(ui.card()!.textContent).toContain(note);
  // No displays offered: the default start action has no rule to state.
  await using fallback = await openPopover();
  await act(async () =>
    fallback.emit({
      ...available,
      screen: { ...available.screen, displays: [], currentDisplayId: undefined },
    }),
  );
  expect(fallback.button("Start screen mirror")).not.toBeNull();
  expect(fallback.card()!.textContent).not.toContain(note);
});

it("keeps the More settings out of the Share Source card on the iPhone", async () => {
  await using ui = await openPopover({ isPad: false });
  await act(async () => ui.emit(screens));
  const card = ui.card()!;
  expect(ui.button("Studio")).not.toBeNull();
  expect(ui.button("Close display options")).toBeNull();
  if (!isAndroid) expect(card.style.width).toBe("288px");
  for (const moved of ["Quality", "Keys", "Spaces", "Split at fold"]) {
    expect(card.textContent, moved).not.toContain(moved);
  }
});

it("draws Full Screen and App Window together in one Share Source", async () => {
  await using ui = await openPopover();
  await act(async () =>
    ui.emit({ ...macOffer, screen: { ...macOffer.screen, displays: screens.screen.displays } }),
  );
  const card = ui.card()!;
  // One surface answers both questions: the Mac's displays and the window.
  expect(card.textContent).toContain("Full Screen");
  expect(card.textContent).toContain("App Window");
  expect(ui.button("Studio")).not.toBeNull();
  expect(ui.button("Share an App Window…")).not.toBeNull();
  // The rule note is the display section's footer, not the window's.
  expect(card.textContent).toContain("One display at a time.");
});

it("opens and closes Share Source from one tap on its trigger", async () => {
  await using ui = await openPopover();
  // A mounted trigger with nothing pending opens on the first tap.
  expect(ui.card()).not.toBeNull();
  // The same tap while it is open closes it, never a no-op.
  await ui.press("Open display options");
  expect(ui.card()).toBeNull();
  // And the next tap opens a fresh surface.
  await ui.press("Open display options");
  expect(ui.card()).not.toBeNull();
});

it("dismisses the Display picker on an outside tap", async () => {
  await using ui = await openPopover();
  expect(ui.card()).not.toBeNull();
  await ui.dismissPicker();
  expect(ui.card()).toBeNull();
});

it("dismisses the Display picker with the Back escape gesture", async () => {
  await using ui = await openPopover();
  if (isAndroid) {
    // TalkBack's Back reaches the stage's hardware-Back listener (the native
    // sheet dialog owns it first on a device).
    await act(async () => {
      captured.back.at(-1)!();
    });
  } else {
    const card = ui.card()!;
    await act(async () => {
      card.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    });
  }
  expect(ui.card()).toBeNull();
});

it("keeps the bar buttons when no card or sheet can open", async () => {
  // 200x200 is narrower than the anchored card's minimum.
  await using ui = await openPopover({ openDisplay: false, window: { width: 200, height: 200 } });
  await ui.press("Open display options");
  if (isAndroid) {
    // The platform sheet needs no anchor slot, so it still presents.
    expect(ui.card()).not.toBeNull();
    await ui.dismissPicker();
  } else {
    expect(ui.card()).toBeNull();
  }
  // The bar is persistent: the exit and the menu never disappear.
  expect(ui.button("Disconnect")).not.toBeNull();
  expect(ui.button("More options")).not.toBeNull();
});

it("keeps the bar reachable in a compact landscape pane with the IME up", async () => {
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    // The keyboard top (y55) falls inside the reveal handle's band (from y8), so the column
    // above it is zero high and no chip fits: the small icon handle is the accessible fallback.
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 844, height: 390 },
      insets: { top: 0, bottom: 20, left: 0, right: 0 },
    });
    expect(ui.button("Disconnect")).not.toBeNull();
    expect(ui.button("More options")).not.toBeNull();
    // No key strip is invented when the IME leaves no room for it.
    expect(ui.container.querySelector('[aria-label="Key row"]')).toBeNull();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps Disconnect on the bar in a pane where no card can open", async () => {
  // 200x200 is narrower than the anchored card's minimum: the bar still owns
  // the one exit, so the person is never stranded without a way out.
  await using ui = await openPopover({ window: { width: 200, height: 200 } });
  expect(ui.button("Disconnect")).not.toBeNull();
  if (isAndroid) {
    expect(ui.card()).not.toBeNull();
    await ui.dismissPicker();
  } else {
    expect(ui.card()).toBeNull();
  }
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

it("keeps the Display card clear of the visible IME rail and the keyboard", () => {
  // A bottom rail on a 393x852 window with a 200-high IME (safe bottom 34):
  // the rail sits 12 pt above the keyboard, 56 pt tall.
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
  const visibleRail: MirrorRect = {
    x: 16.5,
    y: keyboardTop - 12 - 56,
    width: 360,
    height: 56,
  };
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

it("keeps a trackpad deck rect clear of the card (pure planner)", () => {
  // The planner contract: a deck under everything leaves no card at all.
  expect(
    derivePopoverSlot({
      window: { width: 393, height: 852 },
      safeArea: { top: 59, bottom: 34, left: 0, right: 0 },
      rail: { x: 16, y: 750, width: 361, height: 56 },
      inputDeck: { x: 0, y: 0, width: 393, height: 820 },
    }),
  ).toBeNull();
});

it("keeps the chrome fixed around a trackpad deck", async () => {
  const inputDeck: MirrorRect = { x: 1100, y: 0, width: 250, height: 60 };
  await using ui = await openPopover({ window: { width: 1350, height: 900 }, inputDeck });
  // The chrome bands are reserved by the spec geometry, not moved by the deck.
  // The Android top bar starts at the safe top and is 56 dp tall.
  expect(chromeRect(ui.controls()!)).toEqual(
    isAndroid ? { x: 0, y: 0, width: 1350, height: 56 } : { x: 0, y: 28, width: 1350, height: 52 },
  );
  const card = ui.card();
  expect(card).not.toBeNull();
  const cardRect = {
    x: Number.parseFloat(card!.style.left || "0"),
    y: Number.parseFloat(card!.style.top || "0"),
    width: Number.parseFloat(card!.style.width || "0"),
    height: Number.parseFloat(card!.style.maxHeight || "0"),
  };
  expect(overlaps(cardRect, inputDeck)).toBe(false);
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
  if (!isAndroid) {
    const cardRect = {
      x: Number.parseFloat(card!.style.left || "0"),
      y: Number.parseFloat(card!.style.top || "0"),
      width: Number.parseFloat(card!.style.width || "0"),
      height: Number.parseFloat(card!.style.maxHeight || "0"),
    };
    // The planned card starts at y696 with 292 of room; the deck cuts it to 104.
    expect(cardRect).toEqual({ x: 120, y: 696, width: 288, height: 104 });
    expect(overlaps(cardRect, inputDeck)).toBe(false);
  }

  // A deck over the card's head leaves nothing to open: the anchored opening
  // retires. The native sheet is not placed against the deck, so it stays.
  environment.inputDeck = { x: 0, y: 700, width: 800, height: 300 };
  await ui.rerender();
  expect(ui.card() === null).toBe(!isAndroid);
});

it("keeps the Display card off a trackpad deck", async () => {
  const inputDeck: MirrorRect = { x: 100, y: 100, width: 200, height: 100 };
  await using ui = await openPopover({ window: { width: 1350, height: 900 }, inputDeck });
  const card = ui.card();
  expect(card).not.toBeNull();
  const cardRect = {
    x: Number.parseFloat(card!.style.left || "0"),
    y: Number.parseFloat(card!.style.top || "0"),
    width: Number.parseFloat(card!.style.width || "0"),
    height: Number.parseFloat(card!.style.maxHeight || "0"),
  };
  expect(overlaps(cardRect, inputDeck)).toBe(false);
});

it("does not relocate the bar for an input deck", async () => {
  const plain = await openPopover({ window: { width: 1350, height: 900 } });
  const plainRect = chromeRect(plain.controls()!);
  await plain[Symbol.asyncDispose]();
  await using ui = await openPopover({
    window: { width: 1350, height: 900 },
    inputDeck: { x: 200, y: 0, width: 190, height: 32 },
  });
  expect(chromeRect(ui.controls()!)).toEqual(plainRect);
});

it("keeps the key strip and the Display card above the software keyboard", async () => {
  keyboard.visible = true;
  keyboard.height = 240;
  try {
    await using ui = await openPopover({ window: { width: 920, height: 420 } });
    const strip = ui.container.querySelector<HTMLElement>('[aria-label="Key row"]');
    expect(strip).not.toBeNull();
    const stripY = Number.parseFloat(strip!.style.top || "0");
    const stripHeight = Number.parseFloat(strip!.style.height || "0");
    expect(stripY + stripHeight).toBeLessThanOrEqual(420 - 240);
    const card = ui.card()!;
    expect(card).not.toBeNull();
    // The anchored card ends above the IME; the native sheet is a dialog over
    // the whole window and owns its own inset.
    if (!isAndroid) {
      expect(
        Number.parseFloat(card.style.top) + Number.parseFloat(card.style.maxHeight),
      ).toBeLessThanOrEqual(420 - 240);
    }
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps one item set in the Duo's strip in book posture", async () => {
  await using ui = await openPopover({
    openDisplay: false,
    window: { width: 673, height: 841 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 336, y: 0, width: 8, height: 841 },
    },
  });
  const rail = ui.controls()!;
  const labels = [...rail.querySelectorAll("button")].map((b) => b.getAttribute("aria-label"));
  // Upright, the Duo uses the same top strip as the Galaxy grammar and keeps
  // to one page of the fold, too narrow for Help; Keyboard is the bottom-corner
  // button, not a bar item. The input mode switch follows Display, so Trackpad
  // is one press.
  expect(labels).toEqual([
    "Disconnect",
    "Open display options",
    "Switch to Trackpad",
    "More options",
  ]);
  // The Fit/Fill switch is a Scaling menu row, never a rail chip.
  expect(ui.button("Fit screen")).toBeNull();
  expect(ui.button("Fill")).toBeNull();
});

it("draws one keyboard control and keeps it reachable while the IME is open", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  const keyboardButtons = (ui: Awaited<ReturnType<typeof openPopover>>) =>
    [...ui.container.querySelectorAll("button")].filter((button) =>
      /^(Hide|Show) keyboard$/.test(button.getAttribute("aria-label") ?? ""),
    );
  try {
    {
      await using flat = await openPopover();
      await startSharedControl(flat);
      await flat.rerender();
      expect(keyboardButtons(flat)).toHaveLength(1);
    }
    await using duo = await openPopover({
      window: { width: 673, height: 841 },
      insets: { top: 32, bottom: 20, left: 0, right: 0 },
      posture: {
        orientation: "vertical",
        bent: true,
        rect: { x: 336, y: 0, width: 8, height: 841 },
      },
    });
    await startSharedControl(duo);
    await duo.rerender();
    expect(keyboardButtons(duo)).toHaveLength(1);
    expect(keyboardButtons(duo)[0]!.getAttribute("aria-label")).toBe("Hide keyboard");
    if (!isAndroid) {
      // Upright, the Duo draws the horizontal strip: the bar keeps the one
      // Keyboard toggle, and the strip beside the fold holds keys only.
      const bar = duo.controls()!;
      const labels = [...bar.querySelectorAll("button")].map((b) => b.getAttribute("aria-label"));
      expect(labels).toContain("Switch to Trackpad");
      expect(labels).toContain("Hide keyboard");
      const strip = duo.container.querySelector('[aria-label="Key row"]')!;
      expect(strip.querySelector('button[aria-label="Hide keyboard"]')).toBeNull();
    }
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it.skipIf(isAndroid)(
  "keeps the Duo key row's one Close action in the bar when only keys are open",
  async () => {
    await using duo = await openPopover({
      window: { width: 673, height: 841 },
      insets: { top: 32, bottom: 20, left: 0, right: 0 },
      posture: {
        orientation: "vertical",
        bent: true,
        rect: { x: 336, y: 0, width: 8, height: 841 },
      },
    });
    await startSharedControl(duo);
    await duo.rerender();
    expect(duo.container.querySelector('[aria-label="Key row"]')).toBeNull();
    await duo.press("More options");
    await duo.press("Keys");
    const strip = duo.container.querySelector('[aria-label="Key row"]')!;
    expect(strip).not.toBeNull();
    // The bar owns the row's one toggle and names closing it Close keys.
    const bar = duo.controls()!;
    const barLabels = [...bar.querySelectorAll("button")].map((b) => b.getAttribute("aria-label"));
    expect(barLabels).toContain("Close keys");
    expect(barLabels).not.toContain("Hide keyboard");
    expect(barLabels).not.toContain("Show keyboard");
    const keyboardButtons = () =>
      [...duo.container.querySelectorAll("button")].filter((button) =>
        /^(Hide keyboard|Show keyboard|Close keys)$/.test(button.getAttribute("aria-label") ?? ""),
      );
    expect(keyboardButtons()).toHaveLength(1);
    expect(bar.contains(keyboardButtons()[0]!)).toBe(true);
    expect(strip.querySelector('button[aria-label="Close keys"]')).toBeNull();
    expect(strip.querySelector('button[aria-label="Hide keyboard"]')).toBeNull();
    // Closing the row is local: no IME is up, so the Mac is never asked.
    native.setRouteKeyboard.mockClear();
    await duo.press("Close keys");
    expect(duo.container.querySelector('[aria-label="Key row"]')).toBeNull();
    expect(duo.controls()!.querySelector('button[aria-label="Close keys"]')).toBeNull();
    expect(duo.button("Show keyboard")).not.toBeNull();
    expect(native.setRouteKeyboard).not.toHaveBeenCalled();
  },
);

it("short landscape with no IME room keeps one keyboard owner: dismissal reachable, lost grant inert", async () => {
  // A 390 pt pane with a 300 pt IME cannot hold the 44 pt strip under the
  // bar: the bar owns the one Keyboard control instead of inventing a strip.
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({
      isPad: false,
      window: { width: 844, height: 700 },
      insets: { top: 0, bottom: 21, left: 59, right: 59 },
    });
    await startSharedControl(ui);
    const keyboardButtons = () =>
      [...ui.container.querySelectorAll("button")].filter((button) =>
        /^(Hide|Show) keyboard$/.test(button.getAttribute("aria-label") ?? ""),
      );
    // The IME arrives, then the pane turns into a short landscape with room
    // for the strip: the strip owns the one Hide action, the bar none.
    keyboard.visible = true;
    keyboard.height = 200;
    environment.window = { width: 844, height: 390 };
    await ui.rerender();
    const strip = ui.container.querySelector('[aria-label="Key row"]');
    expect(strip).not.toBeNull();
    expect(keyboardButtons()).toHaveLength(1);
    expect(strip!.contains(keyboardButtons()[0]!)).toBe(true);
    // The IME grows past that room: no strip is invented, the bar owns the
    // one control instead of both drawing it.
    keyboard.height = 300;
    await ui.rerender();
    expect(ui.container.querySelector('[aria-label="Key row"]')).toBeNull();
    expect(keyboardButtons()).toHaveLength(1);
    await act(async () =>
      ui.emit({
        ...activeControl,
        screen: { ...activeControl.screen, controlKeyboard: true },
      }),
    );
    await ui.rerender();
    expect(keyboardButtons()).toHaveLength(1);
    expect(keyboardButtons()[0]!.getAttribute("aria-label")).toBe("Hide keyboard");
    // Reachable dismissal: the press hides the IME through the live grant.
    await act(async () => keyboardButtons()[0]!.click());
    expect(native.setRouteKeyboard).toHaveBeenCalledExactlyOnceWith(
      "fixture-owner",
      "fixture-focus",
      false,
      "11111111-1111-4111-8111-111111111111",
    );
    // Lost grant: the IME is still up, so Hide stays reachable and dismisses
    // it locally without another Mac call.
    await act(async () => ui.emit(screens));
    await ui.rerender();
    expect(keyboardButtons()).toHaveLength(1);
    expect(keyboardButtons()[0]!.getAttribute("aria-label")).toBe("Hide keyboard");
    expect(keyboardButtons()[0]!.disabled).toBe(false);
    await act(async () => keyboardButtons()[0]!.click());
    expect(native.dismissKeyboard).toHaveBeenCalledTimes(1);
    expect(native.setRouteKeyboard).toHaveBeenCalledTimes(1);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("takes a session error off the live picture after its time and speaks it once", async () => {
  vi.useFakeTimers();
  try {
    await using ui = await openPopover();
    await startSharedControl(ui);
    await act(async () => ui.share({ ...sharing, displayId: "a" }));
    await act(async () =>
      ui.emit({ ...matchedControl, screen: { ...matchedControl.screen, currentDisplayId: "a" } }),
    );
    native.stopRouteControl.mockRejectedValueOnce({ code: "busy", message: "raw" });
    const notice = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    await ui.press("Open display options");
    await ui.press("Match this device");
    await ui.dismissPicker();
    expect(notice()?.textContent).toBe("The Mac is busy.");
    await act(async () => vi.advanceTimersByTimeAsync(16000));
    expect(notice()).toBeNull();
    expect(
      captured.announce.mock.calls.filter(([text]) => text === "The Mac is busy."),
    ).toHaveLength(1);
  } finally {
    vi.useRealTimers();
  }
});

it("makes Split at fold move the live picture and the Display card, and hides it when inert", async () => {
  // A horizontal crease: iOS reports a division with no angle, Android can also
  // report it bent (covered in mirrorLayout); the switch decides the split.
  const hinge = {
    orientation: "horizontal" as const,
    bent: null,
    rect: { x: 0, y: 420, width: 840, height: 40 },
  };
  await using ui = await openPopover({
    isPad: true,
    window: { width: 840, height: 900 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    posture: hinge,
  });
  await startSharedControl(ui);
  const pictureRect = (): MirrorRect => {
    const style = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!.style;
    return {
      x: Number.parseFloat(style.left || "0"),
      y: Number.parseFloat(style.top || "0"),
      width: Number.parseFloat(style.width || "0"),
      height: Number.parseFloat(style.height || "0"),
    };
  };
  const cardHeight = () => Number.parseFloat(ui.card()!.style.maxHeight || "0");
  const readCard = async () => {
    await ui.press("Open display options");
    const height = cardHeight();
    await ui.dismissPicker();
    return height;
  };
  // Split on by default: the picture stops above the crease and the card is
  // planned in the one pane it can use.
  const splitPicture = pictureRect();
  expect(splitPicture.y + splitPicture.height).toBeLessThanOrEqual(hinge.rect.y);
  const splitCard = await readCard();
  await ui.press("More options");
  // The same row on every device: the crease geometry decides, not the platform.
  const row = ui.button("Split at fold")!;
  expect(row).not.toBeNull();
  expect(row.getAttribute("aria-checked")).toBe("true");
  await ui.press("Split at fold");
  // Off: one picture spans the fold, and the card may plan across it too.
  const mergedPicture = pictureRect();
  expect(mergedPicture.height).toBeGreaterThan(splitPicture.height);
  expect(mergedPicture.y + mergedPicture.height).toBeGreaterThan(hinge.rect.y + hinge.rect.height);
  // The Android Display card is a native sheet with no JS height to compare.
  if (!isAndroid) expect(await readCard()).not.toBe(splitCard);
  // With the keyboard over the lower pane the split has no deck to control, so
  // the switch is not offered: on and off would promise the same unusable pane.
});

it("keeps X, Display, help and overflow together on an iPad-width bar", async () => {
  for (const window of [
    { width: 768, height: 1024 },
    { width: 1024, height: 768 },
  ]) {
    await using ui = await openPopover({
      openDisplay: false,
      window,
      insets: { top: 24, bottom: 20, left: 0, right: 0 },
    });
    // One bar: never a wide panel holding only one action.
    for (const label of [
      "Disconnect",
      "Open display options",
      "Gestures and help",
      "More options",
    ]) {
      expect(ui.button(label), `${window.width} ${label}`).not.toBeNull();
    }
    // The Fit/Fill switch is a Scaling menu row now, not a bar chip.
    expect(ui.button("Fit screen")).toBeNull();
    expect(ui.button("Fill")).toBeNull();
  }
});

it("keeps the key strip and its hide button above an open keyboard", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({
      window: { width: 673, height: 841 },
      insets: { top: 32, bottom: 20, left: 0, right: 0 },
    });
    const strip = ui.container.querySelector<HTMLElement>('[aria-label="Key row"]')!;
    expect(strip).not.toBeNull();
    const rect = {
      y: Number.parseFloat(strip.style.top || "0"),
      height: Number.parseFloat(strip.style.height || "0"),
    };
    // The strip docks immediately above the IME (keyboard top at 541).
    expect(rect.y + rect.height).toBeLessThanOrEqual(841 - 300);
    // The pinned hide action is in the same strip.
    expect(ui.button("Hide keyboard")).not.toBeNull();
    // The special keys are one row: no wrapped second line.
    expect(strip.querySelectorAll('[aria-label$="key"]').length).toBeGreaterThanOrEqual(7);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps the base across a picture aspect change and moves it only on a choice", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const wide = { ...viewport, zoom: 1.5, coverZoom: 1.923, maxZoom: 9.615, isCover: false };
  await showPicture(ui, wide);
  await ui.press("More options");
  // Wide picture: the pane is still letterboxed at 1.5, so Fit is selected.
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("false");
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
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("false");
  // Tapping the selected base must preserve a manual zoom.
  await ui.press("Fit screen");
  expect(native.fit).not.toHaveBeenCalled();
  native.fill.mockResolvedValue({ ...wide, zoom: 1.169, isCover: true });
  await ui.press("Fill screen");
  expect(native.fill).toHaveBeenCalledOnce();
  expect(ui.menu()).not.toBeNull();
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("false");
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("true");
  expect(
    ["Fit screen", "Fill screen"].filter(
      (label) => ui.button(label)?.getAttribute("aria-checked") === "true",
    ),
  ).toEqual(["Fill screen"]);
});

it("holds the picture above the key strip through a keyboard shrink", async () => {
  await using ui = await openPopover();
  const picture = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  const pictureBottom = () =>
    Number.parseFloat(picture().style.top || "0") +
    Number.parseFloat(picture().style.height || "0");

  // IME up: the picture ends above the accessory strip. The strip is 44 pt on
  // iOS and 48 dp on Android, hence the platform-branched expectation.
  keyboard.visible = true;
  keyboard.height = 300;
  await ui.rerender();
  const raised = pictureBottom();
  expect(raised).toBe(isAndroid ? 844 - 300 - 48 - 4 : 844 - 300 - 44 - 4);

  // Hide starts: the height is already 0, the reservation is still lifted.
  keyboard.visible = false;
  keyboard.height = 0;
  environment.keyboardReserved = 300;
  await ui.rerender();
  expect(pictureBottom()).toBe(raised);

  // The did event settles: the strip is gone and the picture extends to the
  // bottom corner band (56 dp on Android, 52 pt on iOS, with the 8 pt floor).
  environment.keyboardReserved = null;
  await ui.rerender();
  expect(pictureBottom()).toBe(isAndroid ? 844 - 8 - 56 - 4 : 844 - 8 - 52 - 4);
});

it("holds the switch through a pinch, from either base", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const fit = { ...viewport, zoom: 1, isFit: true, isCover: false, fitAvailable: false };
  await showPicture(ui, fit);
  await ui.press("More options");
  const selected = (label: string) => ui.button(label)?.getAttribute("aria-checked");
  expect(selected("Fit screen")).toBe("true");
  // From Fit the pinch passes the cover, then an idle cover reading arrives.
  // Without the hold that reading would select Fill.
  for (const zoom of [1.4, 2.6]) {
    await act(async () => ui.emitViewport({ ...fit, zoom, isFit: false, gesture: "pinching" }));
  }
  await act(async () => ui.emitViewport({ ...fit, zoom: 2.6, isFit: false, isCover: true }));
  expect(selected("Fit screen")).toBe("true");
  expect(selected("Fill screen")).toBe("false");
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
  expect(selected("Fill screen")).toBe("true");
  // From Fill it pinches back in, losing the cover reading; still Fill,
  // because no choice was made.
  for (const zoom of [1.6, 1.2]) {
    await act(async () =>
      ui.emitViewport({ ...fit, zoom, isFit: false, isCover: false, gesture: "pinching" }),
    );
  }
  await act(async () => ui.emitViewport({ ...fit, zoom: 1.2, isFit: false, isCover: false }));
  expect(selected("Fit screen")).toBe("false");
  expect(selected("Fill screen")).toBe("true");
});

it("paints the selected scaling mode in More", async () => {
  await using ui = await openPopover({ openDisplay: false });
  // The merged viewport fixture is cover-based; this case needs the letterboxed base.
  const wide = { ...viewport, zoom: 1.5, coverZoom: 1.923, maxZoom: 9.615, isCover: false };
  await showPicture(ui, wide);
  await ui.press("More options");
  // Wide picture: the pane is still letterboxed at 1.5, so Fit is selected.
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("false");
  // A tall picture covers the same pane at the same zoom: Fill takes over.
  // A real covering picture reports the cover base; the synthetic reading says so too.
  await act(async () =>
    ui.emitViewport({
      ...wide,
      isCover: true,
      picture: { width: 600, height: 900 },
      fitted: { width: 333, height: 500 },
      coverZoom: 1.169,
      maxZoom: 5.845,
    }),
  );
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("false");
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("true");
});

it("shows the settled zoom level in More > Scaling and no badge over the picture", async () => {
  await using ui = await openPopover({ openDisplay: false });
  const wide = { ...viewport, zoom: 1.5, coverZoom: 1.923, maxZoom: 9.615, isCover: false };
  await showPicture(ui, wide);
  // The stream carries no tap-to-fit badge over the picture.
  expect(ui.container.querySelector('[aria-label*="tap to fit"]')).toBeNull();
  await ui.press("More options");
  expect(ui.button("Scaling")?.getAttribute("aria-valuetext")).toBe("1.5×");
  const note = ui.button("1.5×")!;
  expect(note.getAttribute("aria-disabled")).toBe("true");
  // Back at fit the level disappears from the menu too.
  await act(async () => ui.emitViewport({ ...wide, zoom: 1, isFit: true, isCover: false }));
  expect(ui.button("Scaling")?.getAttribute("aria-valuetext")).toBeNull();
  expect(ui.button("1.5×")).toBeNull();
});

it("reopens the Display picker without duplicating any bar control", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await showPicture(ui);
  await ui.press("Open display options");
  expect(ui.card()).not.toBeNull();
  // The bar keeps its Display trigger while the picker is open (spec §4).
  expect(ui.button("Open display options")).not.toBeNull();
  await ui.dismissPicker();
  expect(ui.card()).toBeNull();
  expect(ui.container.querySelectorAll('[aria-label="Open display options"]')).toHaveLength(1);
});

it("names Fit window in Scaling on a window share", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emit(screens));
  await act(async () => ui.share(approved));
  await act(async () => ui.emitViewport({ ...viewport, zoom: 1, isFit: true, isCover: false }));
  await ui.press("More options");
  expect(ui.button("Fit window")).not.toBeNull();
  expect(ui.button("Fit screen")).toBeNull();
});

it("switches Fit and Fill in More on the mounted picture without dismissing it", async () => {
  await using ui = await openPopover({ openDisplay: false, isPad: false });
  const commandArgs = [{ animated: true }];
  const fitted = { ...viewport, zoom: 1, isFit: true, isCover: false, fitAvailable: false };
  await showPicture(ui, fitted);
  native.fit.mockResolvedValue(fitted);
  native.fill.mockResolvedValue(viewport);
  await ui.press("More options");
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Fit screen")?.getAttribute("aria-disabled")).toBe("false");
  expect(ui.button("Reset zoom")).toBeNull();
  await ui.press("Fit screen");
  expect(native.fit).not.toHaveBeenCalled();
  await ui.press("Fill screen");
  expect(native.fill).toHaveBeenCalledExactlyOnceWith(...commandArgs);
  expect(ui.button("Fill screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Fill screen")?.getAttribute("aria-disabled")).toBe("false");
  expect(ui.button("Fill screen")?.disabled).toBe(false);
  expect(ui.button("Reset zoom")).toBeNull();
  await ui.press("Fill screen");
  expect(native.fill).toHaveBeenCalledTimes(1);
  await ui.press("Fit screen");
  expect(native.fit).toHaveBeenCalledExactlyOnceWith(...commandArgs);
  expect(ui.button("Fit screen")?.getAttribute("aria-checked")).toBe("true");
  expect(ui.button("Reset zoom")).toBeNull();

  await act(async () => ui.emitViewport({ ...fitted, coverZoom: 1, maxZoom: 5 }));
  expect(ui.button("Fill screen")?.getAttribute("aria-disabled")).toBe("true");
  await ui.press("Fill screen");
  expect(native.fill).toHaveBeenCalledTimes(1);

  await act(async () => ui.emitViewport({ ...viewport, isCover: false, zoom: 1.5 }));
  await ui.press("Reset zoom");
  expect(native.fit).toHaveBeenCalledTimes(2);
});

// Android presents the native sheet, whose IME handling is the platform's;
// the card's rect math is iOS only.
it.skipIf(isAndroid)("bounds the help sheet above the IME in a cramped pane", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 390, height: 568 },
    });
    await ui.press("Gestures and help");
    const help = ui.container.querySelector<HTMLElement>('[data-testid="mirror-help"]')!;
    const strip = ui.container.querySelector<HTMLElement>('[aria-label="Key row"]')!;
    const helpBottom =
      Number.parseFloat(help.style.top || "0") + Number.parseFloat(help.style.maxHeight || "0");
    expect(helpBottom).toBeLessThanOrEqual(Number.parseFloat(strip.style.top || "0") - 8);
    expect(Number.parseFloat(help.style.maxHeight || "0")).toBeGreaterThan(0);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("shows Help on a tall bar and folds it when the keyboard is cramped", async () => {
  {
    await using tall = await openPopover({
      openDisplay: false,
      window: { width: 900, height: 1350 },
    });
    // 1350 pt leaves far more than 280 above the pill: the dedicated ? shows.
    expect(tall.button("Gestures and help")).not.toBeNull();
    await tall.press("More options");
    expect(tall.container.textContent).not.toContain("Gestures & help");
  }
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using cramped = await openPopover({
      openDisplay: false,
      window: { width: 320, height: 568 },
    });
    // 568 - 300 = 268 < 280: Help folds into the overflow.
    expect(cramped.button("Gestures and help")).toBeNull();
    await cramped.press("More options");
    expect(cramped.container.textContent).toContain("Gestures & help");
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps Help in the Duo's More sheet, never a second bar glyph", async () => {
  const window = { width: 1350, height: 900 };
  const insets = { top: 32, bottom: 20, left: 0, right: 0 };
  const metrics = {
    ...window,
    hasHinge: true,
    horizontalSizeClass: "regular" as const,
    verticalBarEdge: "right" as const,
    safeArea: { ...insets, right: 56 },
    reservedRegions: [],
  };
  // Help is a More row on the Duo: the system bar never carries a second glyph
  // for it, whatever the IME does to the column's height.
  for (const height of [0, 600]) {
    keyboard.visible = height > 0;
    keyboard.height = height;
    try {
      await using ui = await openPopover({ openDisplay: false, window, insets, metrics });
      expect(ui.button("Gestures and help"), `IME ${height}`).toBeNull();
      await ui.press("More options");
      expect(ui.container.textContent, `IME ${height}`).toContain("Gestures & help");
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
    }
  }
});

it("shows the overflow Help row only when ? is folded", async () => {
  {
    await using wide = await openPopover({ openDisplay: false });
    await wide.press("More options");
    expect(wide.container.textContent).not.toContain("Gestures & help");
  }
  {
    await using narrow = await openPopover({
      openDisplay: false,
      window: { width: 320, height: 568 },
    });
    await narrow.press("More options");
    expect(narrow.container.textContent).toContain("Gestures & help");
  }
});

it("closes the Display picker and the help sheet on an outside tap", async () => {
  await using ui = await openPopover();
  expect(ui.card()).not.toBeNull();
  if (isAndroid) {
    // The native sheet dismisses from its own presentation, not a JS scrim.
    await ui.dismissPicker();
  } else {
    await act(async () =>
      ui.container.querySelector<HTMLElement>('[data-testid="mirror-display-scrim"]')!.click(),
    );
  }
  expect(ui.card()).toBeNull();

  await ui.press("Gestures and help");
  expect(ui.help()).not.toBeNull();
  if (isAndroid) {
    // The native sheet dismisses from its own presentation, not a JS scrim.
    await ui.dismissHelp();
  } else {
    await act(async () =>
      ui.container.querySelector<HTMLElement>('[data-testid="mirror-help-scrim"]')!.click(),
    );
  }
  expect(ui.help()).toBeNull();
});

it("closes the help sheet with Back before the menu", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await ui.press("Gestures and help");
  expect(ui.help()).not.toBeNull();
  if (isAndroid) {
    // Back belongs to the native sheet, which dismisses before any JS handler.
    await ui.dismissHelp();
  } else {
    await act(async () => {
      captured.back.at(-1)!();
    });
  }
  expect(ui.help()).toBeNull();
});

it("closes the help sheet from its Close button and returns focus to the ?", async () => {
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  vi.stubGlobal("requestAnimationFrame", frame);
  await using ui = await openPopover({ openDisplay: false });
  await ui.press("Gestures and help");
  expect(ui.help()).not.toBeNull();
  await ui.closeHelp();
  expect(ui.help()).toBeNull();
  // The restore waits one frame, then focuses the trigger that opened the sheet.
  expect(frame).toHaveBeenCalledTimes(1);
  frame.mock.lastCall![0](0);
  expect(captured.focus).toHaveBeenCalledExactlyOnceWith(42);
});

it("returns focus to More when Help was opened from its menu", async () => {
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  vi.stubGlobal("requestAnimationFrame", frame);
  // A narrow bar folds `?` into More, so the menu row is the only Help entry.
  await using ui = await openPopover({ openDisplay: false, window: { width: 320, height: 568 } });
  await ui.press("More options");
  await ui.press("Gestures & help");
  expect(ui.help()).not.toBeNull();
  await ui.closeHelp();
  expect(ui.help()).toBeNull();
  expect(frame).toHaveBeenCalledTimes(1);
  frame.mock.lastCall![0](0);
  // More opened it, so More takes the focus back: the `?` is not drawn.
  expect(captured.focus).toHaveBeenCalledExactlyOnceWith(43);
});

it("resolves Help's focus target against the layout at close, not at open", async () => {
  const frame = vi.fn<(callback: FrameRequestCallback) => number>(() => 1);
  vi.stubGlobal("requestAnimationFrame", frame);
  await using ui = await openPopover({ openDisplay: false, window: { width: 900, height: 1350 } });
  await ui.press("Gestures and help");
  expect(ui.help()).not.toBeNull();
  // A rotation or the keyboard folding the bar happens while the sheet is
  // open: `?` is gone by the time it closes.
  environment.window = { width: 320, height: 568 };
  await ui.rerender();
  expect(ui.button("Gestures and help")).toBeNull();
  await ui.closeHelp();
  frame.mock.lastCall![0](0);
  // The origin is re-resolved at close: More, the control still drawn.
  expect(captured.focus).toHaveBeenCalledExactlyOnceWith(43);
});

it("keeps Help readable at max type with the keyboard nearly full", async () => {
  await using ui = await openPopover({ window: { width: 320, height: 568 } });
  // A live control grant lets the cramped iOS card drop the IME.
  await startSharedControl(ui);
  environment.fontScale = 3.12;
  keyboard.visible = true;
  keyboard.height = 540;
  const imeRequests = native.setRouteKeyboard.mock.calls.length;
  try {
    await ui.rerender();
    await ui.press("More options");
    await ui.press("Gestures & help");
    expect(ui.help()).not.toBeNull();
    // The last gesture is in the sheet at the largest type under the IME.
    expect(ui.container.textContent).toContain("Pinch = local zoom (Fit resets)");
    if (isAndroid) {
      // The native sheet owns the IME: nothing asks the Mac to drop it.
      expect(native.setRouteKeyboard.mock.calls.length).toBe(imeRequests);
      await ui.dismissHelp();
      expect(ui.help()).toBeNull();
      return;
    }
    const help = ui.container.querySelector<HTMLElement>('[data-testid="mirror-help"]')!;
    // The panel keeps its floor: header plus one readable row, never zero.
    const floor = helpPanelMinimums(3.12);
    expect(Number.parseFloat(help.style.maxHeight || "0")).toBeGreaterThanOrEqual(floor.readable);
    // Close sits outside the scroller, and the rows scroll under it, so the
    // last gesture stays reachable however short the pane is.
    const close = ui.button("Close help")!;
    expect(help.contains(close)).toBe(true);
    const scroller = help.querySelector<HTMLElement>('[data-scroll="true"]')!;
    expect(scroller.textContent).toContain("Pinch = local zoom (Fit resets)");
    expect(help.contains(scroller)).toBe(true);
    expect(scroller.contains(close)).toBe(false);
    // The guaranteed floor never runs off the window.
    expect(
      Number.parseFloat(help.style.top || "0") + Number.parseFloat(help.style.maxHeight || "0"),
    ).toBeLessThanOrEqual(568);
    // Cramped with the IME up: the sheet drops it through the live grant.
    expect(native.setRouteKeyboard).toHaveBeenCalledWith(
      "fixture-owner",
      "fixture-focus",
      false,
      activeControl.screen.controlRevision,
    );
    // None of that reached the Mac as input.
    expect(native.sendRouteKey).not.toHaveBeenCalled();
    // With the IME gone the layout recomputes and the sheet presents full.
    keyboard.visible = false;
    keyboard.height = 0;
    await ui.rerender();
    const settled = ui.container.querySelector<HTMLElement>('[data-testid="mirror-help"]')!;
    expect(Number.parseFloat(settled.style.maxHeight || "0")).toBeGreaterThanOrEqual(
      floor.readable,
    );
  } finally {
    environment.fontScale = 1;
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

// The VoiceOver escape gesture is iOS's; Android's sheet closes from Back.
it.skipIf(isAndroid)("closes the help sheet on the assistive escape gesture", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await ui.press("Gestures and help");
  const help = ui.container.querySelector<HTMLElement>('[data-testid="mirror-help"]')!;
  // The sheet is modal, so the reader cannot wander into the chrome behind it.
  expect(help.getAttribute("aria-modal")).toBe("true");
  await act(async () => {
    help.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
  });
  expect(ui.container.querySelector('[data-testid="mirror-help"]')).toBeNull();
});

it("draws one item set in every chrome grammar", async () => {
  // The grammar is measured from platform + hinge + the system's side bar,
  // never passed in. A flat window is the top bar everywhere; a sideways Duo
  // with a vertical bar edge is the right rail on iOS only. Android must never
  // dock the right rail.
  const insets = { top: 32, bottom: 20, left: 0, right: 0 };
  const window = { width: 1350, height: 900 };
  let flatRect = { x: 0, y: 0, width: 0, height: 0 };
  {
    await using flat = await openPopover({ window, insets });
    flatRect = chromeRect(flat.controls()!);
    for (const label of ["Disconnect", "Open display options", "More options"]) {
      expect(flat.button(label), `flat ${label}`).not.toBeNull();
    }
  }
  await using vertical = await openPopover({
    window,
    insets,
    metrics: {
      ...window,
      hasHinge: true,
      horizontalSizeClass: "regular",
      verticalBarEdge: "right",
      safeArea: insets,
      reservedRegions: [],
    },
    posture: {
      orientation: "vertical",
      bent: true,
      rect: { x: 671, y: 0, width: 8, height: 900 },
    },
  });
  if (isAndroid) {
    // Android is always the Galaxy grammar: the crease never docks a rail, and
    // the bar keeps to the controls' page.
    expect(chromeRect(vertical.controls()!)).toEqual({ ...flatRect, width: 663 });
  } else {
    // iOS with a vertical bar edge: UIKit draws the bar, the stage draws no chrome.
    expect(vertical.controls()).toBeNull();
  }
  // The same actions exist in both grammars.
  for (const label of ["Disconnect", "Open display options", "More options"]) {
    expect(vertical.button(label), `vertical ${label}`).not.toBeNull();
  }
  expect(vertical.button("Fit screen")).toBeNull();
});

it("draws the key strip disabled until control is active", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    // A live picture with no control grant: the strip exists, every key refuses.
    expect(ui.button("Escape key")?.disabled).toBe(true);
    // Paste has no sender without a grant: it is left out, never a grey key.
    expect(ui.button("Paste from clipboard")).toBeNull();
    await startSharedControl(ui);
    // The grant enables the same keys; nothing is added or removed.
    expect(ui.button("Escape key")?.disabled).toBe(false);
    expect(ui.container.querySelectorAll('[aria-label="Escape key"]')).toHaveLength(1);
    expect(ui.button("Paste from clipboard")).not.toBeNull();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("latches a modifier to exactly the next key and sends F-keys with bits", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    await startSharedControl(ui);
    native.sendRouteKey.mockClear();
    const revision = activeControl.screen.controlRevision;
    // Latch Command, press Escape: the event carries the bit once (1 << 20).
    await ui.press("Command key");
    await ui.press("Escape key");
    expect(native.sendRouteKey).toHaveBeenLastCalledWith(
      "fixture-owner",
      "fixture-focus",
      41,
      1 << 20,
      revision,
    );
    // The latch is consumed: the next key has no bits.
    await ui.press("Tab key");
    expect(native.sendRouteKey).toHaveBeenLastCalledWith(
      "fixture-owner",
      "fixture-focus",
      43,
      0,
      revision,
    );
    // Function keys carry the latched bits too (F1 = usage 58, Shift 1 << 17).
    await ui.press("Shift key");
    await ui.press("F1 key");
    expect(native.sendRouteKey).toHaveBeenLastCalledWith(
      "fixture-owner",
      "fixture-focus",
      58,
      1 << 17,
      revision,
    );
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("pastes the clipboard through the text sender under the active grant", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    clipboardRead.mockResolvedValue("hello");
    await startSharedControl(ui);
    native.sendRouteKey.mockClear();
    native.sendRouteText.mockClear();
    await ui.press("Paste from clipboard");
    expect(native.sendRouteText).toHaveBeenCalledExactlyOnceWith(
      "fixture-owner",
      "fixture-focus",
      "hello",
      activeControl.screen.controlRevision,
    );
    // Paste is text, not a Cmd+V chord.
    expect(native.sendRouteKey).not.toHaveBeenCalled();
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("sends each key strip usage through the HID key path and never asks for control", async () => {
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover();
    await startSharedControl(ui);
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
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("draws the real bar with Keyboard, help and Stop reachable", async () => {
  await using ui = await openPopover({
    isPad: false,
    window: { width: 844, height: 390 },
    insets: { top: 0, bottom: 0, left: 0, right: 0 },
  });
  await startSharedControl(ui);
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    await ui.rerender();
    // Ultra-short landscape folds Keyboard into the top bar: one line, no
    // corner duplicate, every action still a real target.
    const bar = ui.controls()!;
    expect(chromeRect(bar)).toEqual(
      isAndroid ? { x: 0, y: 0, width: 844, height: 56 } : { x: 0, y: 4, width: 844, height: 52 },
    );
    for (const label of [
      "Disconnect",
      "Open display options",
      "Hide keyboard",
      "Gestures and help",
      "More options",
    ]) {
      expect(ui.button(label), label).not.toBeNull();
    }
    expect(ui.container.querySelectorAll('[aria-label="Hide keyboard"]')).toHaveLength(1);
    expect(ui.button("Disconnect")?.disabled).toBe(false);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("keeps the ultra-short case explicit: one Keyboard in the top bar, no strip", async () => {
  keyboard.visible = true;
  keyboard.height = 335;
  try {
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 844, height: 390 },
      insets: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    await ui.rerender();
    // The 55 pt strip above the IME cannot hold the 44 pt strip below the bar:
    // no accessory row is invented, and the one Keyboard button is in the bar.
    expect(ui.container.querySelector('[aria-label="Key row"]')).toBeNull();
    expect(ui.container.querySelectorAll('[aria-label="Hide keyboard"]')).toHaveLength(1);
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("shows the Mac's quality in the menu and sends one preset over the same session", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  // The Quality section lives in the anchored overflow, not the Display picker.
  expect(ui.card()).toBeNull();
  await ui.press("More options");
  await ui.press("Quality");
  const auto = ui.button("Auto");
  expect(auto).not.toBeNull();
  expect(auto!.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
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
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  // Quality lives in the overflow menu now; the Display picker never lists it.
  await ui.press("More options");
  await ui.press("Quality");
  native.changeQualityField.mockResolvedValueOnce({
    field: "bitrate",
    requested: 150_000_000,
    applied: false,
    settings: hostSettingsState(15_000_000),
  });
  await ui.press("More options");
  await ui.press("Quality");
  await ui.press("Extreme, 150 Mbps");
  expect(ui.button("Auto")).not.toBeNull();
  expect(ui.button("Extreme, 150 Mbps")!.getAttribute("aria-selected")).toBe("false");
  expect(ui.container.textContent).toContain("The Mac kept Balanced; Extreme is not supported.");
});

it("keeps the quality page across a display change without touching the session", async () => {
  await using ui = await openPopover({ openDisplay: false });
  await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
  await ui.press("More options");
  await ui.press("Quality");
  await act(async () => ui.emit(screens));
  expect(ui.button("Auto")).not.toBeNull();
  expect(native.changeQuality).not.toHaveBeenCalled();
  expect(native.shareRoute).not.toHaveBeenCalled();
});

it("lays every quality row out on a book-fold pane, on one side of the crease", async () => {
  await using ui = await openPopover({
    openDisplay: false,
    window: { width: 673, height: 841 },
    insets: { top: 32, bottom: 20, left: 0, right: 0 },
  });
  environment.posture = {
    orientation: "vertical",
    bent: true,
    rect: { x: 336, y: 0, width: 8, height: 841 },
  };
  await ui.rerender();
  try {
    await act(async () => ui.emitHostSettings(hostSettingsState(15_000_000)));
    await ui.press("More options");
    await ui.press("Quality");
    for (const label of [
      "Auto",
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
  } finally {
    environment.posture = null;
  }
});

it("never offers a Control or View choice on the Display picker", async () => {
  await using ui = await openPopover();
  // No badge, no toggle, no view-only copy in any grant state (the spec
  // removed the Control/View UI; the Mac authorizes silently).
  const badge = () => ui.card()?.querySelector('[role="text"]')?.getAttribute("aria-label") ?? null;
  expect(badge()).toBeNull();
  expect(ui.button("Control")).toBeNull();
  await act(async () =>
    ui.emit({
      ...screens,
      window: { offered: false },
      screen: {
        ...screens.screen,
        canControl: true,
        controlState: "active",
        controlRevision: "11111111-1111-4111-8111-111111111111",
        controlKeyboard: false,
      },
    }),
  );
  expect(badge()).toBeNull();
  expect(ui.button("Control")).toBeNull();
  expect(ui.card()?.textContent ?? "").not.toContain("View only");
});

it("pins the Neon chrome tokens on the mounted bar, menu and key strip", async () => {
  // IME up on a full-height pane: the bar keyboard is the active toggle and
  // the single-row strip docks above the keyboard.
  keyboard.visible = true;
  keyboard.height = 300;
  const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";
  const activeFill = isAndroid ? "bg-primary" : "bg-[#0A84FF]";
  const roundSurface = isAndroid ? "bg-card" : "bg-[#222326]";
  const keyRowSurface = isAndroid ? "bg-card" : "bg-[#141517]";
  try {
    await using ui = await openPopover({ openDisplay: false });
    // X is the secondary-destructive tonal target, never a solid red slab.
    const exit = ui.button("Disconnect")!;
    expect(exit.getAttribute("data-class")).toContain("rounded-full");
    expect(exit.getAttribute("data-class")).toContain(roundSurface);
    if (isAndroid) expect(exit.getAttribute("data-class")).toContain("bg-danger");
    else {
      expect(exit.getAttribute("data-class")).toContain("bg-[#FF6961]/[0.16]");
      expect(exit.getAttribute("data-class")).not.toContain("bg-danger");
    }
    // The strip docks above the IME, so its hide action carries the resting
    // tonal circle (the corner toggle is not drawn while the strip is up; the
    // active squircle state is pinned per platform in MirrorChromeSurface.test.tsx).
    const hide = ui.button("Hide keyboard")!;
    expect(hide.getAttribute("aria-selected")).toBe("false");
    expect(hide.getAttribute("data-class")).toContain("rounded-full");
    expect(hide.getAttribute("data-class")).toContain(roundSurface);
    expect(hide.getAttribute("data-class")).not.toContain(activeFill);
    await ui.press("More options");
    // No key grant here: the Keys row is absent rather than a dead row.
    expect(ui.button("Keys")).toBeNull();
    // The key strip is one row owned by the command strip.
    const strip = ui.container.querySelector('[aria-label="Key row"]')!;
    expect(strip.getAttribute("data-class")).toContain(keyRowSurface);
    const keys = [...strip.querySelectorAll('button[aria-label$="key"]')];
    expect(keys.length).toBeGreaterThanOrEqual(7);
    for (const key of keys) {
      expect(key.getAttribute("data-class")).toContain("rounded-full");
      expect(key.getAttribute("data-class")).toContain("bg-secondary");
    }
  } finally {
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

it("offers Keys in More on a live control grant, reading Off then On as it toggles the strip", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await ui.press("More options");
  const keys = () => ui.button("Keys")!;
  expect(keys()).not.toBeNull();
  expect(keys().getAttribute("aria-valuetext")).toBe("Off");
  expect(keys().getAttribute("aria-checked")).toBe("false");
  await ui.press("Keys");
  expect(ui.container.querySelector('[aria-label="Key row"]')).not.toBeNull();
  // The menu row and the strip draw the same accepted state.
  expect(keys().getAttribute("aria-valuetext")).toBe("On");
  expect(keys().getAttribute("aria-checked")).toBe("true");
  await ui.press("Keys");
  expect(ui.container.querySelector('[aria-label="Key row"]')).toBeNull();
  expect(keys().getAttribute("aria-valuetext")).toBe("Off");
  expect(keys().getAttribute("aria-checked")).toBe("false");
});

/**
 * The stage's teardown ledger: every native listener detached, every Back
 * handler removed, the route-inactive subscription released and the delayed
 * focus restore cancelled. Twenty lifetimes, so a per-mount leak accumulates
 * instead of hiding in one mount's noise.
 */
it("releases listeners, subscriptions and timers across twenty stage lifetimes", async () => {
  const frames = { next: 1, pending: new Map<number, FrameRequestCallback>() };
  const stubFrames = () => {
    vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) => {
      const id = frames.next++;
      frames.pending.set(id, callback);
      return id;
    });
    vi.stubGlobal("cancelAnimationFrame", (id: number) => {
      frames.pending.delete(id);
    });
  };
  // A screen reader holds the chrome up; this loop wants the auto-tuck wait.
  environment.screenReader = false;
  try {
    for (let cycle = 0; cycle < 20; cycle++) {
      vi.useFakeTimers();
      try {
        frames.next = 1;
        frames.pending.clear();
        const ui = await openPopover({ autoTuckControls: true });
        stubFrames();
        // Closing the card arms one delayed focus restore and, with the
        // popover hold released, one auto-tuck deadline.
        await ui.dismissPicker();
        expect(frames.pending.size).toBe(1);
        expect(vi.getTimerCount()).toBeGreaterThan(0);
        await ui[Symbol.asyncDispose]();
        // The unmount cancels the frame, clears the tuck timer and detaches
        // everything the stage subscribed.
        expect(frames.pending.size).toBe(0);
        expect(vi.getTimerCount()).toBe(0);
        expect(captured.back).toHaveLength(0);
        expect(activeNativeListeners.size).toBe(0);
        // Three independent subscribers (stage opening, session, zoom) each
        // released their own registration.
        expect(ui.routeInactive.mounted).toBeGreaterThanOrEqual(3);
        expect(ui.routeInactive.unmounted).toBe(ui.routeInactive.mounted);
        expect(ui.routeInactive.retires.size).toBe(0);
      } finally {
        vi.useRealTimers();
      }
    }
  } finally {
    environment.screenReader = true;
  }
});

it("prioritizes a refusal without moving or intercepting the picture and yields to panels", async () => {
  vi.useFakeTimers();
  keyboard.visible = true;
  keyboard.height = 300;
  try {
    await using ui = await openPopover({
      isPad: false,
      window: { width: 430, height: 932 },
      insets: { top: 59, bottom: 34, left: 0, right: 0 },
    });
    await startSharedControl(ui);
    await act(async () =>
      ui.emit({ ...activeControl, screen: { ...activeControl.screen, controlKeyboard: true } }),
    );
    const picture = () =>
      ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!.style.cssText;
    const before = picture();
    await act(async () => ui.slowLink(true));
    native.setRouteKeyboard.mockRejectedValueOnce({ code: "busy", message: "raw" });
    await ui.press("Hide keyboard");
    const notice = () => ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice"]');
    expect(picture()).toBe(before);
    expect(notice()?.dataset.pointerEvents).toBe("none");
    expect(ui.container.textContent).not.toContain("Slow connection.");
    expect(notice()!.style.opacity).toBe("1");
    // Help is the same owner.
    await ui.press("Gestures and help");
    expect(notice()!.style.opacity).toBe("0");
    await ui.closeHelp();
    expect(notice()!.style.opacity).toBe("1");
    await act(async () => vi.advanceTimersByTimeAsync(16000));
    expect(notice()).toBeNull();
    expect(picture()).toBe(before);
    expect(ui.container.textContent).toContain("Slow connection.");
    for (const line of ["The Mac is busy.", "Slow connection. The picture may lag."]) {
      expect(captured.announce.mock.calls.filter(([text]) => text === line)).toHaveLength(1);
    }
  } finally {
    vi.useRealTimers();
    keyboard.visible = false;
    keyboard.height = 0;
  }
});

/** An absolute-positioned anchored surface's rect, as the stage drew it. */
const anchoredRect = (element: HTMLElement): MirrorRect => ({
  x: Number.parseFloat(element.style.left || "0"),
  y: Number.parseFloat(element.style.top || "0"),
  width: Number.parseFloat(element.style.width || "0"),
  height: Number.parseFloat(element.style.maxHeight || element.style.height || "0"),
});

// The Duo's right rail is the iOS grammar; Android always draws the Galaxy bar.
const duoOnly = it.skipIf(isAndroid);

duoOnly(
  "tucks the Duo rail after 8 s, swallows the first rail tap, and reveals from the handle",
  async () => {
    vi.useFakeTimers();
    vi.setSystemTime(1_000);
    environment.screenReader = false;
    const window = { width: 951, height: 669 };
    const insets = { top: 0, bottom: 34, left: 0, right: 84 };
    try {
      await using ui = await openPopover({
        isPad: false,
        openDisplay: false,
        autoTuckControls: true,
        window,
        insets,
        metrics: {
          ...window,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "right",
          safeArea: insets,
          reservedRegions: [],
        },
      });
      await showPicture(ui);
      expect(ui.button("More options")).not.toBeNull();
      // The rail keeps a full 8 s; only then does it leave, freeing the Mac
      // picture's right edge.
      await act(async () => vi.advanceTimersByTime(7_999));
      expect(ui.button("More options")).not.toBeNull();
      await act(async () => vi.advanceTimersByTime(1));
      expect(ui.button("More options")).toBeNull();
      expect(ui.button("Open display options")).toBeNull();
      // The first tap in the rail's column is swallowed and brings the rail
      // back; it is never forwarded to the Mac as a click.
      const guard = ui.container.querySelector<HTMLElement>(
        '[data-testid="mirror-rail-tap-guard"]',
      );
      expect(guard).not.toBeNull();
      // The guard is the system bar's column, not a stray corner.
      expect(guard!.style.left).toBe("867px");
      expect(guard!.style.width).toBe("84px");
      await act(async () => guard!.click());
      expect(ui.button("More options")).not.toBeNull();
      expect(ui.button("Open display options")).not.toBeNull();
      expect(ui.container.querySelector('[data-testid="mirror-rail-tap-guard"]')).toBeNull();
      // The handle stands on the rail's edge, under the status capsule, and
      // one press brings it back too.
      await act(async () => vi.advanceTimersByTime(8_000));
      expect(ui.button("More options")).toBeNull();
      const handle = ui.button("Show controls");
      expect(handle).not.toBeNull();
      expect(handle!.style.left).toBe("899px");
      expect(handle!.style.top).toBe("232px");
      // One small icon-only target, never a wide labelled pill: the rail's
      // 84 pt column leaves a 44 pt handle at the edge.
      expect(handle!.style.width).toBe("44px");
      expect(handle!.style.height).toBe("44px");
      expect(handle!.textContent).toBe("");
      await ui.press("Show controls");
      expect(ui.button("More options")).not.toBeNull();
      expect(ui.button("Show controls")).toBeNull();
      // The system presents the More menu, so JS keeps its own 8 s wait: the
      // rail tucks on time and the tap guard brings it back.
      await ui.press("More options");
      await act(async () => vi.advanceTimersByTime(7_999));
      expect(ui.button("More options")).not.toBeNull();
      await act(async () => vi.advanceTimersByTime(1));
      expect(ui.button("More options")).toBeNull();
    } finally {
      environment.screenReader = true;
      vi.useRealTimers();
    }
  },
);

const duoRailEdges = [
  {
    edge: "left",
    insets: { top: 0, bottom: 34, left: 84, right: 0 },
    guardLeft: "0px",
    handleLeft: "8px",
    handleRight: "",
    handleTop: "232px",
    symbol: "sidebar.left",
  },
  {
    edge: "right",
    insets: { top: 0, bottom: 34, left: 0, right: 84 },
    guardLeft: "867px",
    handleLeft: "899px",
    handleRight: "",
    handleTop: "232px",
    symbol: "sidebar.right",
  },
] as const;

duoOnly.each(duoRailEdges)(
  "tucks the Duo $edge rail after 8 s with its matching tap guard and reveal handle",
  async (rail) => {
    vi.useFakeTimers();
    vi.setSystemTime(1_000);
    environment.screenReader = false;
    const window = { width: 951, height: 669 };
    try {
      await using ui = await openPopover({
        isPad: false,
        openDisplay: false,
        autoTuckControls: true,
        window,
        insets: rail.insets,
        metrics: {
          ...window,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: rail.edge,
          safeArea: rail.insets,
          reservedRegions: [],
        },
      });
      await showPicture(ui);
      expect(ui.button("Open display options")).not.toBeNull();
      await act(async () => vi.advanceTimersByTime(7_999));
      expect(ui.button("Open display options")).not.toBeNull();
      await act(async () => vi.advanceTimersByTime(1));
      expect(ui.button("Open display options")).toBeNull();
      expect(ui.button("More options")).toBeNull();
      // The tap guard covers the rail's own column, whichever edge the
      // system put the rail on.
      const guard = ui.container.querySelector<HTMLElement>(
        '[data-testid="mirror-rail-tap-guard"]',
      );
      expect(guard).not.toBeNull();
      expect(guard!.style.left).toBe(rail.guardLeft);
      expect(guard!.style.top).toBe("0px");
      expect(guard!.style.width).toBe("84px");
      await act(async () => guard!.click());
      expect(ui.button("Open display options")).not.toBeNull();
      expect(ui.container.querySelector('[data-testid="mirror-rail-tap-guard"]')).toBeNull();
      // The reveal handle sits on the rail's edge with its matching glyph.
      await act(async () => vi.advanceTimersByTime(8_000));
      expect(ui.button("Open display options")).toBeNull();
      const handle = ui.button("Show controls");
      expect(handle).not.toBeNull();
      expect(handle!.style.left).toBe(rail.handleLeft);
      expect(handle!.style.right).toBe(rail.handleRight);
      // Under the status capsule, in the rail's fixed reveal frame.
      expect(handle!.style.top).toBe(rail.handleTop);
      expect(handle!.style.width).toBe("44px");
      expect(handle!.style.height).toBe("44px");
      expect(handle!.textContent).toBe("");
      expect(handle!.querySelector<HTMLElement>("[data-symbol]")?.dataset.symbol).toBe(rail.symbol);
      await ui.press("Show controls");
      expect(ui.button("Open display options")).not.toBeNull();
      expect(ui.button("Show controls")).toBeNull();
    } finally {
      environment.screenReader = true;
      vi.useRealTimers();
    }
  },
);

it("places the reveal handle at the top bar's corner with a down chevron", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({
      isPad: false,
      openDisplay: false,
      autoTuckControls: true,
      window: { width: 844, height: 390 },
      insets: { top: 12, bottom: 21, left: 59, right: 59 },
    });
    await showPicture(ui);
    await act(async () => vi.advanceTimersByTime(4_000));
    expect(ui.button("Open display options")).toBeNull();
    const handle = ui.button("Show controls");
    expect(handle).not.toBeNull();
    expect(handle!.style.left).toBe("67px");
    expect(handle!.style.top).toBe("20px");
    // The platform's own round target, icon only: 44 pt on iOS, 48 dp on Android.
    expect(handle!.style.width).toBe(isAndroid ? "48px" : "44px");
    expect(handle!.style.height).toBe(isAndroid ? "48px" : "44px");
    expect(handle!.textContent).toBe("");
    expect(handle!.querySelector<HTMLElement>("[data-symbol]")?.dataset.symbol).toBe(
      "chevron.down",
    );
    expect(ui.container.querySelector('[data-testid="mirror-rail-tap-guard"]')).toBeNull();
    await ui.press("Show controls");
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

type OpenedMirror = Awaited<ReturnType<typeof openPopover>>;

const duoRailHolds: ReadonlyArray<{
  readonly name: string;
  readonly screenReader: boolean;
  readonly beforeOpen?: () => void;
  readonly arrange?: (ui: OpenedMirror) => Promise<void>;
  readonly release: ((ui: OpenedMirror) => Promise<void>) | null;
}> = [
  {
    name: "the Display picker is open",
    screenReader: false,
    arrange: async (ui) => {
      await ui.press("Open display options");
      expect(ui.card()).not.toBeNull();
    },
    release: async (ui) => {
      await ui.dismissPicker();
    },
  },
  {
    name: "the keyboard is visible",
    screenReader: false,
    beforeOpen: () => {
      keyboard.visible = true;
      keyboard.height = 300;
    },
    release: async (ui) => {
      keyboard.visible = false;
      keyboard.height = 0;
      await ui.rerender();
    },
  },
  {
    name: "the screen reader is on",
    screenReader: true,
    release: null,
  },
  {
    name: "the Disconnect confirmation is up",
    screenReader: false,
    arrange: async (ui) => {
      await ui.press("Disconnect");
      expect(captured.confirm).toHaveBeenCalled();
    },
    release: async () => {
      await act(async () =>
        (captured.confirm.mock.lastCall![0] as { onCancel: () => void }).onCancel(),
      );
    },
  },
];

duoOnly.each(duoRailHolds)(
  "holds the Duo rail while $name and starts a fresh 8 s wait after release",
  async (hold) => {
    vi.useFakeTimers();
    vi.setSystemTime(1_000);
    environment.screenReader = hold.screenReader;
    hold.beforeOpen?.();
    const window = { width: 951, height: 669 };
    const insets = { top: 0, bottom: 34, left: 0, right: 84 };
    try {
      await using ui = await openPopover({
        isPad: false,
        openDisplay: false,
        autoTuckControls: true,
        window,
        insets,
        metrics: {
          ...window,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "right",
          safeArea: insets,
          reservedRegions: [],
        },
      });
      await showPicture(ui);
      await hold.arrange?.(ui);
      // A hold keeps the rail up well past the 8 s idle wait.
      await act(async () => vi.advanceTimersByTime(20_000));
      expect(ui.button("Open display options")).not.toBeNull();
      expect(ui.button("More options")).not.toBeNull();
      expect(ui.button("Show controls")).toBeNull();
      if (hold.release === null) return;
      await hold.release(ui);
      // The release starts a full fresh wait, never the rest of a spent one.
      await act(async () => vi.advanceTimersByTime(7_999));
      expect(ui.button("Open display options")).not.toBeNull();
      expect(ui.button("Show controls")).toBeNull();
      await act(async () => vi.advanceTimersByTime(1));
      expect(ui.button("Open display options")).toBeNull();
      expect(ui.button("Show controls")).not.toBeNull();
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
      environment.screenReader = true;
      vi.useRealTimers();
    }
  },
);

const duoBars = [
  {
    edge: "right" as const,
    insets: { top: 0, bottom: 34, left: 0, right: 84 },
    attachedX: 635,
    tuckedX: 635,
  },
  {
    edge: "left" as const,
    insets: { top: 0, bottom: 34, left: 84, right: 0 },
    attachedX: 96,
    tuckedX: 719,
  },
] as const;

duoOnly.each(duoBars)(
  "settles the control chip against the Duo $edge rail, then drops it when the rail tucks",
  async ({ edge, insets, attachedX, tuckedX }) => {
    vi.useFakeTimers();
    vi.setSystemTime(1_000);
    environment.screenReader = false;
    const window = { width: 951, height: 669 };
    try {
      await using ui = await openPopover({
        isPad: false,
        autoTuckControls: true,
        window,
        insets,
        metrics: {
          ...window,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: edge,
          safeArea: insets,
          reservedRegions: [],
        },
      });
      await startSharedControl(ui);
      const chip = () =>
        ui.container.querySelector<HTMLElement>('[data-testid="mirror-notice-chip"]');
      const held: Sources = {
        ...screens,
        screen: { ...screens.screen, canControl: false, controlHold: "taken" },
      };
      await act(async () => ui.emit(held));
      // The hold is named after 1 s; its banner then settles after 4 s.
      await act(async () => vi.advanceTimersByTimeAsync(1_000));
      await act(async () => vi.advanceTimersByTimeAsync(4_000));
      const attached = chip();
      expect(attached?.textContent).toBe("Another device has control");
      expect(Number.parseFloat(attached!.style.left)).toBe(attachedX);
      expect(Number.parseFloat(attached!.style.top)).toBe(46);
      // The rail tucks after 8 s without interaction; the settled chip stays
      // and re-anchors to the stream without a bar.
      await act(async () => vi.advanceTimersByTimeAsync(3_000));
      expect(ui.button("More options")).toBeNull();
      const free = chip();
      expect(free?.textContent).toBe("Another device has control");
      expect(Number.parseFloat(free!.style.left)).toBe(tuckedX);
      expect(Number.parseFloat(free!.style.top)).toBe(12);
    } finally {
      environment.screenReader = true;
      vi.useRealTimers();
    }
  },
);

it("keeps the controls on a fold page past the idle wait", async () => {
  vi.useFakeTimers();
  vi.setSystemTime(1_000);
  environment.screenReader = false;
  try {
    await using ui = await openPopover({
      openDisplay: false,
      window: { width: 673, height: 841 },
      insets: { top: 32, bottom: 20, left: 0, right: 0 },
      posture: {
        orientation: "vertical",
        bent: true,
        rect: { x: 336, y: 0, width: 8, height: 841 },
      },
    });
    await showPicture(ui);
    expect(ui.button("Open display options")).not.toBeNull();
    // A fold page is geometry, not a rail: even the shorter top-bar wait
    // leaves its controls up so the crease is never handed to the picture.
    await act(async () => vi.advanceTimersByTime(20_000));
    expect(ui.button("Open display options")).not.toBeNull();
    expect(ui.button("Show controls")).toBeNull();
  } finally {
    environment.screenReader = true;
    vi.useRealTimers();
  }
});

duoOnly("keeps the system bar from the first show, never a floating toolbar", async () => {
  const window = { width: 951, height: 669 };
  const insets = { top: 0, bottom: 34, left: 0, right: 84 };
  await using ui = await openPopover({
    isPad: false,
    openDisplay: false,
    window,
    insets,
    metrics: {
      ...window,
      hasHinge: true,
      horizontalSizeClass: "compact",
      verticalBarEdge: "right",
      safeArea: insets,
      reservedRegions: [{ kind: "occlusion", x: 867, y: 0, width: 84, height: 214 }],
    },
  });
  const fit = { ...viewport, zoom: 1, isFit: true, isCover: false, fitAvailable: false };
  await showPicture(ui, fit);
  const picture = ui.container.querySelector<HTMLElement>('[data-testid="mirror-picture"]')!;
  const frame = () => anchoredRect(picture);
  // The column is the one control set from the first frame: full height on
  // the reported edge, never replaced by the bottom floating toolbar.
  const rail = { x: 867, y: 0, width: 84, height: window.height };
  expect(ui.controls()).toBeNull();
  expect(ui.container.querySelector('[data-testid="mirror-dock-handle"]')).toBeNull();
  // Nothing reserves the bar's column: the picture runs under it to the edge
  // and centres between the safe insets (one inset on both ends, the deeper),
  // so a Fit picture has the same black band above and below.
  expect(frame()).toEqual({
    x: 0,
    y: insets.bottom,
    width: window.width,
    height: window.height - insets.bottom * 2,
  });
  const expectInward = (panel: HTMLElement) => {
    const rect = anchoredRect(panel);
    expect(rect.x + rect.width).toBeLessThanOrEqual(rail.x);
    expect(rect.y).toBeGreaterThanOrEqual(insets.top);
    expect(rect.y + rect.height).toBeLessThanOrEqual(window.height - insets.bottom);
    expect(picture.dataset.pointerEvents).toBe("none");
  };
  await ui.press("Open display options");
  expectInward(ui.card()!);
  await ui.dismissPicker();
  await ui.press("More options");
  await ui.press("Gestures & help");
  expectInward(ui.container.querySelector<HTMLElement>('[data-testid="mirror-help"]')!);
  await ui.press("Close help");
  await ui.press("Scaling");
  native.fill.mockResolvedValue(viewport);
  native.fit.mockResolvedValue(fit);
  await ui.press("Fill screen");
  await ui.press("Fit screen");
  expect(native.fill).toHaveBeenCalledOnce();
  expect(native.fit).toHaveBeenCalledOnce();
  await ui.press("Open display options");
  expectInward(ui.card()!);
  await ui.dismissPicker();
  expect(picture.dataset.pointerEvents).toBe("auto");

  // The keyboard reserves its space inside the picture; the bar still floats.
  environment.keyboardReserved = 300;
  await ui.rerender();
  expect(frame().width).toBe(window.width);
  expect(frame().height).toBeLessThan(window.height - insets.bottom);
  environment.keyboardReserved = null;
  await ui.rerender();
  expect(frame()).toEqual({
    x: 0,
    y: insets.bottom,
    width: window.width,
    height: window.height - insets.bottom * 2,
  });
  expect(captured.viewAttaches).toBe(1);
});

duoOnly(
  "951x669 with an 84 pt bar: More and Display cards stay clear of the rail lane and capsule",
  async () => {
    keyboard.visible = true;
    keyboard.height = 300;
    try {
      await using ui = await openPopover({
        window: { width: 951, height: 669 },
        insets: { top: 0, bottom: 34, left: 0, right: 84 },
        posture: {
          orientation: "vertical",
          bent: true,
          rect: { x: 471, y: 0, width: 8, height: 669 },
        },
        metrics: {
          width: 951,
          height: 669,
          hasHinge: true,
          horizontalSizeClass: "compact",
          verticalBarEdge: "right",
          safeArea: { top: 0, bottom: 34, left: 0, right: 84 },
          reservedRegions: [],
          // The tall capsule vector: the bar limit is the capsule's bottom.
          rightBarInsets: { top: 214, bottom: 34, left: 0, right: 0 },
        },
      });
      await startSharedControl(ui);
      // The system bar stands in the right safe band: these checks are against it.
      const rail = { x: 951 - 84, y: 0, width: 84, height: 669 };
      // The system capsule lives in the same band.
      const capsule = { x: 951 - 84, y: 0, width: 84, height: 214 };
      const keyboardRect = { x: 0, y: 669 - 300, width: 951, height: 300 };
      const check = (name: string, rect: MirrorRect) => {
        expect(overlaps(rect, rail), `${name} over the rail`).toBe(false);
        expect(overlaps(rect, capsule), `${name} over the capsule`).toBe(false);
        expect(overlaps(rect, keyboardRect), `${name} under the IME`).toBe(false);
      };
      await ui.press("Open display options");
      check("Display card", anchoredRect(ui.card()!));
      await ui.dismissPicker();
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
    }
  },
);

it.skipIf(!isAndroid)(
  "lets a flat Galaxy picture extend under the controls until the IME opens",
  async () => {
    environment.screenReader = false;
    try {
      await using ui = await openPopover({
        window: { width: 844, height: 712 },
        insets: { top: 32, bottom: 20, left: 0, right: 0 },
      });
      await startSharedControl(ui);
      const picture = () => ui.container.querySelector('[role="img"]')!.parentElement!;
      expect(picture().style.top).toBe("0px");
      expect(picture().style.height).toBe("712px");
      keyboard.visible = true;
      keyboard.height = 300;
      // The keyboard hook owns the IME render in the app; this harness's
      // keyboard is plain mutable state, so ask for the render it would send.
      await ui.rerender();
      await act(async () => ui.emit(activeControl));
      expect(Number.parseFloat(picture().style.height)).toBeLessThanOrEqual(412);
    } finally {
      environment.screenReader = true;
      keyboard.visible = false;
      keyboard.height = 0;
    }
  },
);

it("routes audio through More without opening Display and offers no control request", async () => {
  await using ui = await openPopover();
  await startSharedControl(ui);
  await act(async () => ui.share({ ...sharing, displayId: "a" }));
  const revision = "22222222-2222-4222-8222-222222222222";
  await act(async () =>
    ui.emit({
      ...activeControl,
      screen: { ...activeControl.screen, mirrorAudio: { revision, sound: "off", mic: "off" } },
    }),
  );
  await ui.press("More options");
  await ui.press("Mac audio");
  await ui.press("Use this device's mic on the Mac");
  expect(native.setMirrorAudio.mock.calls).toEqual([
    [owner, "fixture-focus", revision, "sound", true],
    [owner, "fixture-focus", revision, "mic", true],
  ]);
  native.requestRouteControl.mockClear();
  // A Mac takeback offers control again. The phone asks by itself: no button
  // and no menu row comes back, and the just-lost grant backs off first.
  await act(async () =>
    ui.emit({
      ...activeControl,
      screen: { ...activeControl.screen, controlState: "available", controlRevision: revision },
    }),
  );
  expect(controlRequestLabels(ui.container)).toEqual([]);
  expect(menuRequestLabels(ui)).toEqual([]);
  expect(native.requestRouteControl).not.toHaveBeenCalled();
});

/** Any drawn control-request affordance: the removed ones all began "Request". */
function controlRequestLabels(container: HTMLElement): string[] {
  return [...container.querySelectorAll<HTMLElement>("[aria-label]")]
    .map((node) => node.getAttribute("aria-label") ?? "")
    .filter((label) => label.startsWith("Request"));
}

function menuRequestLabels(ui: Awaited<ReturnType<typeof openPopover>>): string[] {
  return [...(ui.menu()?.querySelectorAll<HTMLElement>('[role="menuitem"]') ?? [])]
    .map((row) => row.getAttribute("aria-label") ?? "")
    .filter((label) => label.startsWith("Request"));
}

async function takeBackControl(ui: Awaited<ReturnType<typeof openPopover>>) {
  await startSharedControl(ui);
  const granted = { ...activeControl.screen, currentDisplayId: "a" };
  await act(async () => ui.emit({ ...activeControl, screen: granted }));
  expect(ui.button("Show keyboard")?.disabled).toBe(false);
  const screen = { ...granted, controlRevision: "22222222-2222-4222-8222-222222222222" };
  await act(async () =>
    ui.emit({ ...activeControl, screen: { ...screen, controlState: "available" } }),
  );
  return screen;
}

it.skipIf(!isAndroid)(
  "asks again by itself after a Mac takeback and waits for a new grant before typing",
  async () => {
    await using ui = await openPopover();
    const screen = await takeBackControl(ui);
    // No control-request button comes back: the session asks on its own.
    expect(controlRequestLabels(ui.container)).toEqual([]);
    expect(ui.button("Show keyboard")?.disabled).toBe(true);
    await ui.press("Show keyboard");
    expect(native.requestRouteControl).not.toHaveBeenCalled();
    expect(native.setRouteKeyboard).not.toHaveBeenCalled();
    // A new grant arms typing; nothing was typed on the way there.
    await act(async () => ui.emit({ ...activeControl, screen }));
    expect(ui.button("Show keyboard")?.disabled).toBe(false);
    expect(native.setRouteKeyboard).not.toHaveBeenCalled();
  },
);

it("announces Display disabled when the pane has no room for its card", async () => {
  // 240 x 240 leaves the top bar drawn but cannot hold the smallest card.
  await using ui = await openPopover({
    openDisplay: false,
    window: { width: 240, height: 240 },
  });
  const display = ui.button("Open display options");
  expect(display).not.toBeNull();
  if (isAndroid) {
    // The native sheet needs no anchor slot: the control stays enabled and
    // the platform surface presents.
    expect(display?.disabled).toBe(false);
    await ui.press("Open display options");
    expect(ui.card()).not.toBeNull();
    await ui.dismissPicker();
    return;
  }
  expect(display?.disabled).toBe(true);
  expect(display?.getAttribute("aria-disabled")).toBe("true");
  await ui.press("Open display options");
  expect(ui.card()).toBeNull();
});

/**
 * The iPad grammar's exact geometry: the 52 pt top bar at max(safeTop, 24) + 4
 * and the Display card the title opens, anchored 8 pt under it and cut at the
 * safe bottom. Pins the rects so a layout change cannot move them silently.
 */
const ipadPanes = [
  {
    name: "portrait 820x1180",
    window: { width: 820, height: 1180 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 820, height: 52 },
    card: { x: 64, y: 88, width: 288, height: 1072 },
  },
  {
    name: "landscape 1180x820",
    window: { width: 1180, height: 820 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 1180, height: 52 },
    card: { x: 64, y: 88, width: 288, height: 712 },
  },
  {
    name: "short Stage Manager 700x430",
    window: { width: 700, height: 430 },
    insets: { top: 0, bottom: 8, left: 0, right: 0 },
    // Too short to read as a tablet by size alone: the traits say regular.
    regular: true,
    bar: { x: 0, y: 28, width: 700, height: 52 },
    card: { x: 64, y: 88, width: 288, height: 334 },
  },
  {
    name: "Split View narrow 507x1024",
    window: { width: 507, height: 1024 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 507, height: 52 },
    card: { x: 64, y: 88, width: 288, height: 916 },
  },
] as const;

duoOnly.each(ipadPanes)(
  "anchors the Display picker exactly in the iPad pane $name",
  async (pane) => {
    await using ui = await openPopover({
      window: pane.window,
      insets: pane.insets,
      ...("regular" in pane
        ? {
            metrics: {
              ...pane.window,
              horizontalSizeClass: "regular" as const,
              verticalSizeClass: "regular" as const,
              verticalBarEdge: "none" as const,
              safeArea: pane.insets,
              reservedRegions: [],
            },
          }
        : {}),
    });
    expect(ui.card()).not.toBeNull();
    const bar = chromeRect(ui.controls()!);
    const card = anchoredRect(ui.card()!);
    expect(bar).toEqual(pane.bar);
    expect(card).toEqual(pane.card);
    // The dropdown anchors under the bar with one 8 pt gap, never over it.
    expect(card.y).toBe(bar.y + bar.height + 8);
    expect(overlaps(card, bar)).toBe(false);
    // Inside the safe area on every side.
    expect(card.x).toBeGreaterThanOrEqual(pane.insets.left);
    expect(card.x + card.width).toBeLessThanOrEqual(pane.window.width - pane.insets.right);
    expect(card.y).toBeGreaterThanOrEqual(pane.insets.top);
    expect(card.y + card.height).toBeLessThanOrEqual(pane.window.height - pane.insets.bottom);
  },
);
