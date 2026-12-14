// @vitest-environment jsdom
/**
 * The anchored Display picker on iPad: exact-rect fixtures for each iPad pane
 * and the one dismissal contract.
 *
 * This file mounts the real MirrorStage through the same mock shape as
 * MirrorDisplayPopover.test.tsx (which owns the broad stage coverage); it only
 * pins the picker's placement and its ways out. The top bar is the 52 pt iPad
 * grammar at y = max(safeTop, 24) + 4, the picker is the card the Display title
 * opens, and the 44 pt corner-button band is the round button the chrome model
 * reports at this pane's right edge (bottom-right, or folded into the top bar
 * when the pane is shorter than 480 pt).
 */
import {
  act,
  type ComponentProps,
  type CSSProperties,
  type ReactNode,
  type RefObject,
} from "react";
import { createRoot } from "react-dom/client";
import { describe, expect, it, test, vi } from "vite-plus/test";

import type { Sources } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorStage } from "./MirrorStage";
import { deriveMirrorChrome } from "./mirrorChrome.ts";
import { derivePopoverSlot, type MirrorRect } from "./mirrorLayout.ts";

const environment = vi.hoisted(() => ({
  screenReader: true,
  /** The route's interactive and foreground props (AppState is not driven here). */
  active: true,
  foreground: true,
  keyboardLift: 0,
  keyboardReserved: null as number | null,
  window: { width: 820, height: 1180 },
  insets: { top: 24, left: 0, right: 0, bottom: 20 },
  deviceType: "pad" as "phone" | "duo-folded" | "duo-unfolded" | "pad",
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
  getShareState: vi.fn(),
  fit: vi.fn(),
  fill: vi.fn(),
  zoomBy: vi.fn(),
  endRouteFocus: vi.fn(),
  stopSharingRoute: vi.fn<(owner: string) => Promise<void>>(),
  disconnectRoute: vi.fn<(owner: string) => Promise<void>>(),
  shareRoute: vi.fn(),
  requestRouteControl: vi.fn(),
  stopRouteControl: vi.fn(),
  setRouteKeyboard: vi.fn(),
  setRouteInputMode: vi.fn(),
  sendRouteKey: vi.fn(),
  requestWindowChoices: vi.fn(),
  getHostSettings: vi.fn(),
  changeQuality: vi.fn(),
  connectRoute: vi.fn<() => Promise<void>>(),
  addListener: vi.fn(),
}));

const captured = vi.hoisted(() => ({
  presses: new WeakMap<HTMLButtonElement, () => void>(),
  longPresses: new WeakMap<HTMLButtonElement, () => void>(),
  confirm: vi.fn(),
  focus: vi.fn(),
  announce: vi.fn(),
  measure: vi.fn<(callback: (x: number, y: number, w: number, h: number) => void) => void>(),
  viewport: null as ((viewport: { width: number; height: number }) => void) | null,
  capsule: { onHeight: null as ((height: number) => void) | null },
  /** Registered hardware-Back consumers; the stage adds and removes its own. */
  backHandlers: [] as Array<() => boolean>,
  /** The card's assistive escape gesture, captured from its GlassSurface. */
  escape: null as (() => void) | null,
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
        onViewportChange?: (event: { nativeEvent: { width: number; height: number } }) => void;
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
    testID,
  }: {
    children?: ReactNode;
    style?: unknown;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    testID?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-testid={testID}
      style={domStyles.toDom(style) as CSSProperties | undefined}
    >
      {children}
    </div>
  );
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
      isReduceMotionEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: captured.focus,
      announceForAccessibility: captured.announce,
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: {
      addEventListener: (_event: string, handler: () => boolean) => {
        captured.backHandlers.push(handler);
        return {
          remove() {
            const index = captured.backHandlers.indexOf(handler);
            if (index >= 0) captured.backHandlers.splice(index, 1);
          },
        };
      },
    },
    useWindowDimensions: () => ({ ...environment.window, fontScale: 1 }),
    Pressable: ({
      accessibilityHint,
      accessibilityLabel,
      accessibilityRole,
      accessibilityState,
      ref,
      children,
      disabled,
      onPress,
      onLongPress,
      style,
      testID,
    }: {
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
      onPress?: () => void;
      onLongPress?: () => void;
      style?: unknown;
      testID?: string;
    }) => (
      <button
        data-testid={testID}
        style={domStyles.toDom(style) as CSSProperties | undefined}
        ref={(node) => {
          if (ref) ref.current = node && { measureInWindow: captured.measure };
          if (node && onPress) captured.presses.set(node, onPress);
          if (node && onLongPress) captured.longPresses.set(node, onLongPress);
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
    onAccessibilityEscape,
    testID,
  }: {
    children: ReactNode;
    style?: unknown;
    role?: string;
    accessibilityLabel?: string;
    onAccessibilityEscape?: () => void;
    testID?: string;
  }) => {
    captured.escape = onAccessibilityEscape ?? null;
    return (
      <div
        role={role}
        aria-label={accessibilityLabel}
        data-testid={testID}
        style={domStyles.toDom(style) as CSSProperties | undefined}
      >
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
  Sheet: ({ children }: { children: ReactNode }) => <section role="dialog">{children}</section>,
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
vi.mock("../../native/native-layout-metrics", () => ({
  useDeviceType: () => environment.deviceType,
}));
vi.mock("./MirrorControlCapsule", async () => {
  const actual =
    await vi.importActual<typeof import("./MirrorControlCapsule")>("./MirrorControlCapsule");
  return {
    MIRROR_CAPSULE_HEIGHT: actual.MIRROR_CAPSULE_HEIGHT,
    MIRROR_CAPSULE_IDLE_MS: actual.MIRROR_CAPSULE_IDLE_MS,
    MIRROR_DOCKED_TOP_PAD: actual.MIRROR_DOCKED_TOP_PAD,
    MirrorControlCapsule: (props: ComponentProps<typeof actual.MirrorControlCapsule>) => {
      captured.capsule.onHeight = props.onHeight ?? null;
      return (
        <div role="toolbar" aria-label="Mirror controls">
          <button aria-label="Open display options" onClick={props.onOpenDisplay}>
            {props.displayName}
          </button>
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

type PopoverEnvironment = {
  window?: { width: number; height: number };
  insets?: { top: number; bottom: number; left: number; right: number };
  /** Whether the helper presses the Display title after mount (the default). */
  openDisplay?: boolean;
};

/** Mount the stage at one pane and, by default, open the Display picker. */
async function openPopover(options: PopoverEnvironment = {}) {
  vi.resetAllMocks();
  live = false;
  owner = "fixture-owner";
  captured.viewport = null;
  captured.capsule.onHeight = null;
  captured.backHandlers.length = 0;
  captured.escape = null;
  environment.keyboardLift = 0;
  environment.keyboardReserved = null;
  environment.window = options.window ?? { width: 820, height: 1180 };
  environment.insets = options.insets ?? { top: 24, left: 0, right: 0, bottom: 20 };
  environment.deviceType = "pad";
  environment.posture = null;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  vi.stubGlobal("expo", { getViewConfig: () => ({}) });
  native.getConnectionState.mockImplementation(async () =>
    live ? connected() : { phase: "idle" },
  );
  native.connectRoute.mockImplementation(async () => {
    live = true;
    emitNative("onConnectionStateChanged", connected());
    emitNative("onSourcesChanged", await native.getSources());
  });
  native.addListener.mockImplementation(() => ({ remove() {} }));
  native.getSources.mockResolvedValue(available);
  native.getShareState.mockResolvedValue({ phase: "none" });
  native.getHostSettings.mockResolvedValue({ supported: false });
  native.stopSharingRoute.mockResolvedValue(undefined);
  native.disconnectRoute.mockResolvedValue(undefined);
  native.shareRoute.mockResolvedValue(undefined);
  const container = document.createElement("div");
  const root = createRoot(container);
  const isRouteActive = () => true;
  const subscribeToRouteInactive = () => () => {};
  const stage = () => (
    <MirrorStage
      macId="fixture-mac"
      revision="fixture-revision"
      active={environment.active}
      foreground={environment.foreground}
      isRouteActive={isRouteActive}
      subscribeToRouteInactive={subscribeToRouteInactive}
      onClose={() => {}}
    />
  );
  await act(async () => root.render(stage()));
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const press = (label: string) => act(async () => button(label)!.click());
  if (options.openDisplay !== false) await press("Open display options");
  return {
    button,
    press,
    controls: () => container.querySelector<HTMLElement>('[data-testid="mirror-chrome"]'),
    card: () => container.querySelector<HTMLElement>('[aria-label="Display options"]'),
    /** The sighted outside-tap scrim: the inset Pressable under the card. */
    scrim: () =>
      [
        ...container.querySelectorAll<HTMLButtonElement>('[aria-label="Close display options"]'),
      ].find((element) => element.style.left === "0px" && element.style.right === "0px") ?? null,
    container,
    async [Symbol.asyncDispose]() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

/** One drawn element's absolute rect, parsed from the DOM style it received. */
const rectOf = (element: HTMLElement): MirrorRect => ({
  x: Number.parseFloat(element.style.left || "0"),
  y: Number.parseFloat(element.style.top || "0"),
  width: Number.parseFloat(element.style.width || "0"),
  height: Number.parseFloat(element.style.maxHeight || element.style.height || "0"),
});

const overlaps = (a: MirrorRect, b: MirrorRect) =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/**
 * The iPad grammar fixtures: exact window, safe area, 52 pt top bar and the
 * card the Display title opens. The corner button is the chrome model's own
 * round 44 pt target at the right edge (in the bottom band, or in the top bar
 * when the pane is shorter than 480 pt).
 */
const ipadFixtures = [
  {
    name: "portrait 820x1180",
    window: { width: 820, height: 1180 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 820, height: 52 },
    corner: { x: 760, y: 1112, width: 44, height: 44 },
    card: { x: 230, y: 88, width: 360, height: 1072 },
  },
  {
    name: "landscape 1180x820",
    window: { width: 1180, height: 820 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 1180, height: 52 },
    corner: { x: 1120, y: 752, width: 44, height: 44 },
    card: { x: 410, y: 88, width: 360, height: 712 },
  },
  {
    name: "short Stage Manager 700x430",
    window: { width: 700, height: 430 },
    insets: { top: 0, bottom: 8, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 700, height: 52 },
    // H < 480 collapses the bottom band; Keyboard folds into the top bar.
    corner: { x: 544, y: 32, width: 44, height: 44 },
    card: { x: 170, y: 88, width: 360, height: 334 },
  },
  {
    name: "Split View narrow 507x1024",
    window: { width: 507, height: 1024 },
    insets: { top: 24, bottom: 20, left: 0, right: 0 },
    bar: { x: 0, y: 28, width: 507, height: 52 },
    corner: { x: 447, y: 956, width: 44, height: 44 },
    card: { x: 73.5, y: 88, width: 360, height: 916 },
  },
] as const;

describe("iPad anchored Display picker", () => {
  test.each(ipadFixtures)("$name: exact bar and card rects", async (fixture) => {
    await using ui = await openPopover({ window: fixture.window, insets: fixture.insets });
    expect(ui.card()).not.toBeNull();
    const bar = rectOf(ui.controls()!);
    const card = rectOf(ui.card()!);
    // The 52 pt bar starts at max(safeTop, 24) + 4 and spans the safe width.
    expect(bar).toEqual(fixture.bar);
    expect(bar.y).toBe(Math.max(fixture.insets.top, 24) + 4);
    expect(bar.height).toBe(52);
    // The dropdown anchors under the bar with one 8 pt gap, never over it.
    expect(card).toEqual(fixture.card);
    expect(card.y).toBe(bar.y + bar.height + 8);
    expect(overlaps(card, bar)).toBe(false);
    // Inside the safe area on every side.
    expect(card.x).toBeGreaterThanOrEqual(fixture.insets.left);
    expect(card.x + card.width).toBeLessThanOrEqual(fixture.window.width - fixture.insets.right);
    expect(card.y).toBeGreaterThanOrEqual(fixture.insets.top);
    expect(card.y + card.height).toBeLessThanOrEqual(fixture.window.height - fixture.insets.bottom);
    // Clear of the 44 pt corner-button band: the card ends before the round
    // target's right-edge column starts.
    expect(card.x + card.width).toBeLessThanOrEqual(fixture.corner.x);
  });

  it("keeps the card above the software keyboard and its accessory strip", async () => {
    keyboard.visible = true;
    keyboard.height = 500;
    try {
      await using ui = await openPopover({
        window: { width: 1180, height: 820 },
        insets: { top: 24, bottom: 20, left: 0, right: 0 },
      });
      const bar = rectOf(ui.controls()!);
      const card = rectOf(ui.card()!);
      expect(bar).toEqual({ x: 0, y: 28, width: 1180, height: 52 });
      // The same slot, cut at the IME's top edge (820 - 500).
      expect(card).toEqual({ x: 410, y: 88, width: 360, height: 232 });
      expect(card.y + card.height).toBeLessThanOrEqual(820 - 500);
    } finally {
      keyboard.visible = false;
      keyboard.height = 0;
    }
  });

  it("flips above only when the anchor sits below the free space, never above the bar", () => {
    const window = { width: 700, height: 430 };
    const safeArea = { top: 0, bottom: 8, left: 0, right: 0 };
    // The picker's real rail is the Display title in the top bar: the space
    // above it is outside the safe area, so the card opens below.
    expect(
      derivePopoverSlot({
        window,
        safeArea,
        rail: { x: 64, y: 28, width: 240, height: 52 },
      }),
    ).toEqual({
      kind: "card",
      placement: "below",
      rect: { x: 0, y: 88, width: 700, height: 334 },
    });
    // The same short pane with a bottom anchor flips above it: the policy is
    // anchor-relative, not a fixed side.
    expect(
      derivePopoverSlot({
        window,
        safeArea,
        rail: { x: 64, y: 350, width: 240, height: 52 },
      }),
    ).toEqual({
      kind: "card",
      placement: "above",
      rect: { x: 0, y: 0, width: 700, height: 342 },
    });
  });

  it("dismisses on outside tap and reopens from the title", async () => {
    await using ui = await openPopover();
    expect(ui.card()).not.toBeNull();
    // The scrim and the card head share one close label; the scrim is the
    // inset Pressable, and it is the sighted outside tap.
    const scrim = ui.scrim();
    expect(scrim).not.toBeNull();
    await act(async () => scrim!.click());
    expect(ui.card()).toBeNull();
    await ui.press("Open display options");
    expect(ui.card()).not.toBeNull();
  });

  it("dismisses on hardware Back and consumes it only while open", async () => {
    await using ui = await openPopover();
    expect(captured.backHandlers).toHaveLength(1);
    let consumed: boolean | undefined;
    await act(async () => {
      consumed = captured.backHandlers[0]!();
    });
    expect(consumed).toBe(true);
    expect(ui.card()).toBeNull();
    // The listener leaves with the card: a second Back belongs to the route.
    expect(captured.backHandlers).toHaveLength(0);
  });

  it("dismisses on the assistive escape gesture", async () => {
    await using ui = await openPopover();
    expect(captured.escape).not.toBeNull();
    await act(async () => captured.escape!());
    expect(ui.card()).toBeNull();
  });
});
