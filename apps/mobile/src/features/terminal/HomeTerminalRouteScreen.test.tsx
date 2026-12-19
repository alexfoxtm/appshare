import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

// react-dom is the renderer in these tests; its act() gate must be on.
(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const mocks = vi.hoisted(() => {
  const appStateListeners = new Set<{ type: string; handler: (state: string) => void }>();
  // Navigation events are independent: a blur is not a dismiss.
  const navListeners = new Map<string, Set<() => void>>();
  const selection = Object.freeze({
    macId: "0123456789ABCDEF",
    revision: "rev_1",
    owner: "terminal-owner-1",
  });
  const flags = {
    appState: "active",
    focused: true,
    scopedInput: false,
    focusRead: false,
    bridge: true,
  };
  const focusListeners = new Set<() => void>();
  // The window the layout budget reads; tests set the Galaxy sizes they need.
  const window = { width: 412, height: 915 };
  // The presentation's safe area; a test may move the capsule to the right or
  // raise the home indicator before a render.
  const safe = { top: 0, bottom: 0, left: 0, right: 0 };
  // A real goBack is a removal request, so the native beforeRemove guard sees
  // it before the route would pop. Tests can still observe the call itself.
  const goBack = vi.fn(() => {
    const event = { preventDefault: vi.fn(), data: { action: { type: "GO_BACK" } } };
    for (const listener of navListeners.get("beforeRemove") ?? []) {
      (listener as unknown as (event: unknown) => void)(event);
    }
  });
  const navigate = vi.fn();
  // What the top route currently carries, as navigate() replaces it.
  const top = { selection } as { selection: unknown };
  // setParams updates the route that owns it, exactly as React Navigation does.
  const setParams = vi.fn((params: { selection?: unknown }) => {
    if (params.selection !== undefined) top.selection = params.selection;
  });
  // One stable navigation: a new object per render would restart the screen's
  // layout effect on every render.
  const navigation = {
    isFocused: () => flags.focused,
    setParams,
    dispatch: vi.fn(),
    addListener: (event: string, listener: () => void) => {
      const listeners = navListeners.get(event) ?? new Set();
      listeners.add(listener);
      navListeners.set(event, listeners);
      return () => listeners.delete(listener);
    },
    getState: () => ({
      index: 0,
      routes: [{ key: "route-1", name: "HomeTerminal", params: { selection: top.selection } }],
    }),
    canGoBack: () => true,
    goBack,
    navigate,
  };
  return {
    selection,
    flags,
    safe,
    top,
    window,
    focusListeners,
    appStateListeners,
    navListeners,
    navigation,
    goBack,
    navigate,
    setParams,
    confirm: vi.fn(),
    alert: vi.fn(),
    hold: vi.fn(),
    reserve: vi.fn(() => true),
    cancel: vi.fn(),
    sendKey: vi.fn(async () => true),
    sendScopedKey: vi.fn(async () => true),
    readInput: vi.fn<(_owner: string) => Promise<unknown>>(),
    keepAwakeActivate: vi.fn(async (_tag: string) => {}),
    keepAwakeDeactivate: vi.fn(async (_tag: string) => {}),
    surface: undefined as undefined | { onStatus: (event: { nativeEvent: unknown }) => void },
    surfaceProps: undefined as undefined | Record<string, unknown>,
    measure: undefined as
      | undefined
      | ((callback: (x: number, y: number, width: number, height: number) => void) => void),
    // The area's layout handler: jsdom does not lay out, so tests fire it.
    onLayout: undefined as undefined | (() => void),
    // The margin wrapper's layout handler: the only report of a parent-origin move.
    wrapperLayout: undefined as undefined | (() => void),
  };
});

vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: mocks.keepAwakeActivate,
  deactivateKeepAwake: mocks.keepAwakeDeactivate,
}));

vi.mock("react-native", async () => {
  const { createElement, forwardRef, useImperativeHandle } = await import("react");
  // React Native style props are arrays of objects; react-dom needs one plain
  // CSS object.
  const css = (style: unknown) =>
    Array.isArray(style)
      ? Object.assign(
          {},
          ...style.flat(Infinity).filter((part) => part && typeof part === "object"),
        )
      : style;
  return {
    ActivityIndicator: () => null,
    AppState: {
      get currentState() {
        return mocks.flags.appState;
      },
      addEventListener: (type: string, handler: (state: string) => void) => {
        const entry = { type, handler };
        mocks.appStateListeners.add(entry);
        return { remove: () => mocks.appStateListeners.delete(entry) };
      },
    },
    Platform: { OS: "android" },
    useWindowDimensions: () => ({ ...mocks.window, fontScale: 1, scale: 1 }),
    Pressable: (props: {
      children?: ReactNode | ((state: { pressed: boolean }) => ReactNode);
      onPress?: () => void;
      accessibilityLabel?: string;
      disabled?: boolean;
      style?: object | ((state: { pressed: boolean }) => object);
    }) => {
      const resolved =
        typeof props.style === "function" ? props.style({ pressed: false }) : props.style;
      return createElement(
        "button",
        {
          "aria-label": props.accessibilityLabel,
          disabled: props.disabled,
          "data-width": (resolved as { width?: number })?.width,
          "data-height": (resolved as { height?: number })?.height,
          onClick: () => {
            if (!props.disabled) props.onPress?.();
          },
        },
        typeof props.children === "function" ? props.children({ pressed: false }) : props.children,
      );
    },
    StyleSheet: { absoluteFill: {}, create: (styles: unknown) => styles },
    ScrollView: (props: {
      children?: unknown;
      style?: unknown;
      contentContainerStyle?: { alignItems?: string; gap?: number };
    }) =>
      createElement(
        "div",
        {
          "data-scroll": "true",
          "data-align": props.contentContainerStyle?.alignItems,
          "data-gap": props.contentContainerStyle?.gap,
          style: css(props.style) as never,
        },
        props.children as never,
      ),
    View: forwardRef(
      (
        props: {
          children?: unknown;
          style?: unknown;
          testID?: string;
          onStartShouldSetResponder?: () => boolean;
          onLayout?: () => void;
        },
        ref,
      ) => {
        // The route measures its content rect; the host only renders there.
        useImperativeHandle(ref, () => ({
          measureInWindow: (
            callback: (x: number, y: number, width: number, height: number) => void,
          ) => mocks.measure?.(callback),
        }));
        // The margin wrapper is the ref-less View carrying onLayout.
        if (ref == null && props.onLayout) mocks.wrapperLayout = props.onLayout;
        if (props.onLayout) mocks.onLayout = props.onLayout;
        return createElement(
          "div",
          {
            "data-testid": props.testID,
            "data-cover": props.onStartShouldSetResponder ? "true" : undefined,
            style: css(props.style) as never,
          },
          props.children as never,
        );
      },
    ),
  };
});

vi.mock("@react-navigation/native", async () => {
  const { useSyncExternalStore } = await import("react");
  return {
    // The real hook subscribes; a plain read would let React Compiler skip the
    // child element and never observe a focus change.
    useIsFocused: () =>
      useSyncExternalStore(
        (listener: () => void) => {
          mocks.focusListeners.add(listener);
          return () => {
            mocks.focusListeners.delete(listener);
          };
        },
        () => mocks.flags.focused,
      ),
    useNavigation: () => mocks.navigation,
  };
});

// The IME as the keyboard controller reports it; `set` notifies subscribers.
const ime = vi.hoisted(() => {
  const listeners = new Set<() => void>();
  const state = { isVisible: false, height: 0 };
  return {
    state,
    listeners,
    set(next: { isVisible: boolean; height: number }) {
      Object.assign(state, next);
      for (const listener of listeners) listener();
    },
  };
});
vi.mock("react-native-keyboard-controller", async () => {
  const { useSyncExternalStore } = await import("react");
  return {
    useKeyboardState: (selector: (state: { isVisible: boolean; height: number }) => unknown) =>
      useSyncExternalStore(
        (listener) => {
          ime.listeners.add(listener);
          return () => ime.listeners.delete(listener);
        },
        () => selector(ime.state),
      ),
  };
});

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ ...mocks.safe }),
}));

type FoldRect = {
  orientation: "horizontal" | "vertical";
  x: number;
  y: number;
  width: number;
  height: number;
};
// The posture observer is native; the test drives its one callback directly.
const hinge = vi.hoisted(() => ({
  emit: undefined as undefined | ((h: FoldRect | null, w: FoldRect | null) => void),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({
  AndroidHingeObserver: (props: { onChange: (h: FoldRect | null, w: FoldRect | null) => void }) => {
    hinge.emit = props.onChange;
    return null;
  },
}));

vi.mock("../../components/ui/Dialog", () => ({
  confirm: mocks.confirm,
  alert: mocks.alert,
}));

vi.mock("../../components/ui/AppText", async () => {
  const { createElement } = await import("react");
  return {
    AppText: (props: { children?: unknown }) =>
      createElement("span", null, props.children as never),
  };
});
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/useToolbarLayout", () => ({
  // The real Android header at scale 1: 56 dp row + 12 top + 7 bottom.
  useToolbarLayout: () => ({ paddingTop: 12, paddingBottom: 7, height: 56 }),
}));
type CapturedMenuAction = {
  readonly id?: string;
  readonly title?: string;
  readonly attributes?: { readonly disabled?: boolean };
};
type CapturedMenuProps = {
  readonly actions: ReadonlyArray<CapturedMenuAction>;
  readonly onPressAction?: (event: { nativeEvent: { event: string } }) => void;
};
const fontMenu = vi.hoisted(() => ({
  withItems: false,
  disabled: { decrease: false, increase: false },
  onDecrease: vi.fn(),
  onIncrease: vi.fn(),
}));
const optionsMenu = vi.hoisted(() => ({
  actions: [] as ReadonlyArray<CapturedMenuAction>,
  onPressAction: undefined as CapturedMenuProps["onPressAction"],
  // The native anchor's imperative show(); the route's own press opens it.
  show: vi.fn(),
}));
// The appearance preference the route reads; layout tests set the font size.
const appearance = vi.hoisted(() => ({ terminalFontSize: 12 }));
vi.mock("../../components/ui/Menu", () => ({
  Menu: (props: {
    accessibilityLabel?: string;
    children?: unknown;
    actions?: ReadonlyArray<CapturedMenuAction>;
    onPressAction?: CapturedMenuProps["onPressAction"];
    menuRef?: { current: { show: () => void } | null } | null;
  }) => {
    optionsMenu.actions = props.actions ?? [];
    optionsMenu.onPressAction = props.onPressAction;
    if (props.menuRef) props.menuRef.current = { show: optionsMenu.show };
    return (
      <button aria-label={props.accessibilityLabel} data-menu="true">
        {props.children as never}
      </button>
    );
  },
}));
vi.mock("../../components/ui/ScreenContent", () => ({
  ScreenContent: (props: { children?: unknown }) => props.children,
}));
vi.mock("../../components/ui/IconButton", () => ({
  IconButton: (props: { accessibilityLabel: string; onPress: () => void }) => (
    <button aria-label={props.accessibilityLabel} onClick={props.onPress} />
  ),
}));

// The react project compiles Platform.OS per test platform.
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

const duo = vi.hoisted(() => ({ on: false }));
// The rail is the system's own bar; only the Duo check is pinned per test.
vi.mock("../../native/useSystemBars", () => ({ useSystemBars: () => duo.on }));
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));
// The system bar's items are UIKit bar buttons; here each one draws as a
// labelled button inside its toolbar, so slots, labels and order are readable.
vi.mock("../../components/ui/Toolbar", async () => {
  const { createElement } = await import("react");
  const Button = (props: {
    accessibilityLabel: string;
    disabled?: boolean;
    onPress?: () => void;
  }) =>
    createElement("button", {
      "aria-label": props.accessibilityLabel,
      disabled: props.disabled,
      onClick: props.onPress,
    });
  const MenuAction = (props: { children?: unknown; disabled?: boolean; onPress?: () => void }) =>
    createElement(
      "button",
      { disabled: props.disabled, onClick: props.onPress },
      props.children as never,
    );
  const Menu = Object.assign(
    (props: { accessibilityLabel: string }) =>
      createElement("div", { "data-menu": "true", "aria-label": props.accessibilityLabel }),
    { Action: MenuAction },
  );
  const Root = (props: { placement?: string; children?: unknown }) =>
    createElement("div", { "data-toolbar": props.placement }, props.children as never);
  return { Toolbar: Object.assign(Root, { Button, Menu, MenuAction }) };
});
vi.mock("../../components/ui/GlassSurface", async () => {
  const { createElement } = await import("react");
  return {
    GlassSurface: (props: {
      children?: unknown;
      style?: unknown;
      testID?: string;
      className?: string;
    }) =>
      createElement(
        "div",
        { "data-testid": props.testID, "data-class": props.className, style: props.style as never },
        props.children as never,
      ),
  };
});

vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    appearance: { terminalFontSize: appearance.terminalFontSize },
    themeAppearance: "dark",
    themeId: "default",
    setTerminalFontSize: () => {},
  }),
}));

vi.mock("./NativeTerminalSurface", async () => {
  const { createElement } = await import("react");
  return {
    TerminalSurface: (props: {
      selection: { owner: string };
      viewerActive?: boolean;
      onStatus: typeof mocks.surface;
    }) => {
      mocks.surface = props as never;
      mocks.surfaceProps = props as never;
      return createElement("div", { "data-terminal-surface": props.selection.owner });
    },
  };
});

vi.mock("./TerminalAccessory", () => ({
  TerminalAccessory: () => null,
  // The Android key row: 48 dp controls + 4 dp padding each side + 1 border.
  TERMINAL_ACCESSORY_HEIGHT: 57,
  useTerminalFontMenu: () =>
    fontMenu.withItems
      ? {
          title: "Text size",
          items: [
            {
              id: "font-decrease",
              title: "Smaller text",
              disabled: fontMenu.disabled.decrease,
              onPress: fontMenu.onDecrease,
            },
            {
              id: "font-increase",
              title: "Larger text",
              disabled: fontMenu.disabled.increase,
              onPress: fontMenu.onIncrease,
            },
          ],
        }
      : {},
}));

vi.mock("./terminalTheme", () => ({
  getMobileTerminalTheme: () => ({
    background: "#000000",
    foreground: "#ffffff",
    mutedForeground: "#888888",
    border: "#333333",
  }),
}));

vi.mock("expo", () => ({
  requireNativeView: () => null,
  requireOptionalNativeModule: () => null,
}));

vi.mock("./homeTerminalView", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./homeTerminalView")>()),
  resolveHomeTerminal: () =>
    mocks.flags.bridge
      ? {
          module: {
            reserveHomeTerminal: mocks.reserve,
            cancelHomeTerminal: mocks.cancel,
            sendHomeTerminalKey: mocks.sendKey,
            ...(mocks.flags.scopedInput
              ? { sendHomeTerminalKeyForPresentation: mocks.sendScopedKey }
              : {}),
            ...(mocks.flags.focusRead
              ? { currentHomeTerminalInputPresentation: mocks.readInput }
              : {}),
            holdHomeTerminalConfirmation: mocks.hold,
          },
          View: () => null,
        }
      : null,
}));

vi.mock("../connection/terminalSelection", () => ({
  consumeTerminal: () => true,
}));

import { TERMINAL_KEEP_AWAKE_TAG } from "./terminalKeepAwake";
import { HomeTerminalHost } from "./HomeTerminalHost";
import { HomeTerminalRouteScreen } from "./HomeTerminalRouteScreen";

/** The owner the mounted native surface was last rendered with. */
function surfaceOwner(): string | undefined {
  return (mocks.surfaceProps?.selection as { owner: string } | undefined)?.owner;
}

/** Flushes the keep-awake transition queue and React's async work. */
async function settle() {
  await act(async () => {
    for (let index = 0; index < 4; index += 1) await Promise.resolve();
  });
}

function setup() {
  const container = document.createElement("div");
  const root = createRoot(container);
  const route = {
    key: "route-1",
    name: "HomeTerminal",
    params: { selection: mocks.selection },
  };
  // The app root: the native Terminal host below the navigator, the route above.
  const render = (next = route) =>
    act(() =>
      root.render(
        <>
          <HomeTerminalHost />
          <HomeTerminalRouteScreen route={next as never} />
        </>,
      ),
    );
  render();
  return {
    container,
    async start() {
      await settle();
    },
    async emit(status: {
      owner: string;
      phase: string;
      input?: { state: "active" | "suspended"; generation: number };
      cellHeight?: number;
    }) {
      act(() => mocks.surface?.onStatus({ nativeEvent: status }));
      await settle();
    },
    async appState(next: string) {
      mocks.flags.appState = next;
      act(() => {
        for (const entry of mocks.appStateListeners) {
          if (entry.type === "change") entry.handler(next);
        }
      });
      await settle();
    },
    async windowFocus(focused: boolean) {
      act(() => {
        for (const entry of mocks.appStateListeners) {
          if (entry.type === (focused ? "focus" : "blur")) entry.handler(mocks.flags.appState);
        }
      });
      await settle();
    },
    /** The route is covered by another screen: it blurs but stays mounted. */
    async blur() {
      mocks.flags.focused = false;
      act(() => {
        for (const listener of mocks.focusListeners) listener();
      });
      await settle();
    },
    /** The covering screen is popped: the same route instance is focused again. */
    async focus() {
      mocks.flags.focused = true;
      act(() => {
        for (const listener of mocks.focusListeners) listener();
      });
      await settle();
    },
    /** Replaces the route params, as navigate() does for an existing route. */
    async rerender(next: { key: string; name: string; params?: { selection: unknown } }) {
      if (next.params) mocks.top.selection = next.params.selection;
      render(next as never);
      await settle();
    },
    /** The parent origin moves without a window-size change: only the margins change. */
    async insets(next: { top: number; bottom: number; left: number; right: number }) {
      Object.assign(mocks.safe, next);
      render();
      act(() => mocks.wrapperLayout?.());
      await settle();
    },
    async press(label: string, options: { readonly last?: boolean } = {}) {
      const buttons = container.querySelectorAll(`[aria-label="${label}"]`);
      const button = options.last ? buttons[buttons.length - 1] : buttons[0];
      if (!(button instanceof HTMLElement)) throw new Error(`missing ${label}`);
      act(() => button.click());
      await settle();
    },
    async dispose() {
      await act(async () => root.unmount());
      await settle();
    },
  };
}

function reset() {
  duo.on = false;
  fontMenu.withItems = false;
  fontMenu.disabled.decrease = false;
  fontMenu.disabled.increase = false;
  fontMenu.onDecrease.mockClear();
  fontMenu.onIncrease.mockClear();
  optionsMenu.actions = [];
  optionsMenu.onPressAction = undefined;
  appearance.terminalFontSize = 12;
  mocks.window.width = 412;
  mocks.window.height = 915;
  hinge.emit = undefined;
  Object.assign(mocks.safe, { top: 0, bottom: 0, left: 0, right: 0 });
  mocks.flags.appState = "active";
  mocks.flags.focused = true;
  mocks.flags.bridge = true;
  mocks.top.selection = mocks.selection;
  mocks.flags.scopedInput = false;
  mocks.flags.focusRead = false;
  mocks.reserve.mockClear();
  mocks.cancel.mockClear();
  mocks.goBack.mockClear();
  mocks.navigate.mockClear();
  mocks.setParams.mockClear();
  mocks.confirm.mockClear();
  mocks.alert.mockClear();
  mocks.hold.mockClear();
  mocks.navigation.dispatch.mockClear();
  mocks.sendKey.mockReset().mockResolvedValue(true);
  mocks.sendScopedKey.mockReset().mockResolvedValue(true);
  mocks.readInput.mockReset().mockResolvedValue(null);
  mocks.keepAwakeActivate.mockClear();
  mocks.keepAwakeDeactivate.mockClear();
  mocks.surface = undefined;
  mocks.surfaceProps = undefined;
  mocks.onLayout = undefined;
  mocks.wrapperLayout = undefined;
  mocks.measure = (callback) => callback(6, 100, 320, 480);
  optionsMenu.show.mockClear();
}

type ConfirmRequest = {
  readonly title: string;
  readonly message?: string;
  readonly confirmText: string;
  readonly cancelText?: string;
  readonly destructive?: boolean;
  readonly onConfirm: () => void;
  readonly onCancel?: () => void;
};

/** The native confirmation the screen last opened; real buttons are native. */
function lastConfirm(): ConfirmRequest {
  const request = mocks.confirm.mock.calls.at(-1)?.[0] as ConfirmRequest | undefined;
  if (!request) throw new Error("no confirmation was opened");
  return request;
}

async function confirmDialog(): Promise<void> {
  const request = lastConfirm();
  await act(async () => request.onConfirm());
  await settle();
}

/** System Back and the in-screen Back both arrive as a navigation removal. */
async function removeRoute() {
  const listeners = [...(mocks.navListeners.get("beforeRemove") ?? [])];
  const event = {
    preventDefault: vi.fn(),
    data: { action: { type: "GO_BACK" } },
  };
  act(() => {
    for (const listener of listeners) (listener as (e: unknown) => void)(event);
  });
  await settle();
  return event;
}

it("keeps the same owner across a short background and only covers it", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    expect(screen.container.querySelector("[data-terminal-surface]")).not.toBeNull();
    expect(screen.container.querySelector("[data-cover]")).toBeNull();
    expect(mocks.keepAwakeActivate).toHaveBeenLastCalledWith(TERMINAL_KEEP_AWAKE_TAG);

    // Backgrounding is not an exit: no cancel, no navigation, the surface and
    // its native attachment stay mounted, and the screen-on lock is released.
    await screen.appState("background");
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(mocks.goBack).not.toHaveBeenCalled();
    expect(screen.container.querySelector("[data-terminal-surface]")).not.toBeNull();
    expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
    expect(mocks.keepAwakeDeactivate).toHaveBeenCalledTimes(1);

    // Returning revalidates the same owner: no new reservation, one acquire.
    await screen.appState("active");
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    expect(mocks.keepAwakeActivate).toHaveBeenCalledTimes(2);
    expect(screen.container.querySelector("[data-cover]")).toBeNull();
  } finally {
    await screen.dispose();
  }
});

it("keeps the same native picture instance across a short background, not just a picture", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const picture = screen.container.querySelector("[data-terminal-surface]");
    expect(picture).not.toBeNull();

    // The cover is a sibling: the native picture must not be remounted (a new
    // instance would drop the attachment the shell lives in).
    await screen.appState("background");
    expect(screen.container.querySelector("[data-terminal-surface]")).toBe(picture);
    await screen.appState("active");
    expect(screen.container.querySelector("[data-terminal-surface]")).toBe(picture);
    expect(mocks.reserve).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});

it("still retires a backgrounded session that has not opened yet", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    // No shell exists yet, so there is nothing to suspend: the reservation is
    // cancelled exactly as native terminates the unopened owner.
    await screen.appState("background");
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it.skipIf(process.env.T3_MOBILE_TEST_PLATFORM !== "android")(
  "covers and releases on Android window blur without retiring the ready owner",
  async () => {
    reset();
    const screen = setup();
    try {
      await screen.start();
      await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
      // Android's notification shade blurs the window without changing AppState.
      await screen.windowFocus(false);
      expect(mocks.cancel).not.toHaveBeenCalled();
      expect(mocks.goBack).not.toHaveBeenCalled();
      expect(mocks.keepAwakeDeactivate).toHaveBeenCalledOnce();
      expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
      expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
      await screen.windowFocus(true);
      expect(mocks.keepAwakeActivate).toHaveBeenCalledTimes(2);
      expect(mocks.reserve).toHaveBeenCalledOnce();
      expect(screen.container.querySelector("[data-cover]")).toBeNull();
    } finally {
      await screen.dispose();
    }
  },
);

it("ignores a late key refusal and ready event across an inactive episode", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const old = Promise.withResolvers<boolean>();
    mocks.sendKey.mockReturnValueOnce(old.promise);
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledOnce();
    await screen.appState("background");
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.appState("active");
    await act(async () => old.resolve(false));
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(mocks.reserve).toHaveBeenCalledOnce();
    expect(screen.container.querySelector("[data-terminal-surface]")).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

it.skipIf(process.env.T3_MOBILE_TEST_PLATFORM !== "android")(
  "waits for native resume, fences a late key, and ignores old Android input presentations",
  async () => {
    reset();
    mocks.flags.scopedInput = true;
    const screen = setup();
    try {
      await screen.start();
      const status = { owner: mocks.selection.owner, phase: "ready" };
      const ready = { state: "active", generation: 1 } as const;
      await screen.emit({ ...status, input: { state: "active", generation: 0 } });
      expect(mocks.keepAwakeActivate).not.toHaveBeenCalled();
      expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
      await screen.emit({ ...status, input: ready });
      const old = Promise.withResolvers<boolean>();
      mocks.sendScopedKey.mockReturnValueOnce(old.promise);
      await screen.press("Show keyboard");
      expect(mocks.sendScopedKey).toHaveBeenLastCalledWith(status.owner, 1, "keyboard", 1);

      await screen.windowFocus(false);
      await screen.windowFocus(true);
      expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
      await screen.emit({ ...status, input: { state: "suspended", generation: 2 } });
      await screen.emit({ ...status, input: ready });
      expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
      expect(mocks.keepAwakeActivate).toHaveBeenCalledOnce();
      expect(mocks.cancel).not.toHaveBeenCalled();

      await screen.emit({ ...status, input: { state: "active", generation: 3 } });
      await screen.press("Show keyboard");
      expect(mocks.sendScopedKey).toHaveBeenLastCalledWith(status.owner, 2, "keyboard", 3);
      await act(async () => old.resolve(false));
      expect(mocks.sendKey).not.toHaveBeenCalled();
      expect(mocks.cancel).not.toHaveBeenCalled();
      expect(mocks.reserve).toHaveBeenCalledOnce();
      expect(mocks.keepAwakeActivate).toHaveBeenCalledTimes(2);
    } finally {
      await screen.dispose();
    }
  },
);

it.skipIf(process.env.T3_MOBILE_TEST_PLATFORM !== "android")(
  "reconciles a native resume ahead of delayed RN blur only using real focus readback",
  async () => {
    reset();
    mocks.flags.scopedInput = true;
    mocks.flags.focusRead = true;
    const screen = setup();
    try {
      await screen.start();
      const status = { owner: mocks.selection.owner, phase: "ready" };
      const resumed = { ...status, input: { state: "active", generation: 3 } } as const;
      await screen.emit({ ...status, input: { state: "active", generation: 1 } });
      await screen.emit({ ...status, input: { state: "suspended", generation: 2 } });
      await screen.emit(resumed);
      const focus = Promise.withResolvers<unknown>();
      mocks.readInput.mockReturnValueOnce(focus.promise);
      await screen.windowFocus(false);
      await screen.windowFocus(true);
      expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
      expect(mocks.readInput).toHaveBeenLastCalledWith(status.owner);
      await act(async () => focus.resolve(resumed));
      expect(screen.container.querySelector("[data-cover]")).toBeNull();
      await screen.press("Show keyboard");
      expect(mocks.sendScopedKey).toHaveBeenLastCalledWith(status.owner, 1, "keyboard", 3);

      // An in-flight snapshot from the last focus cannot open the deck after
      // yet another real blur, even when its read happened before that blur.
      const stale = Promise.withResolvers<unknown>();
      mocks.readInput.mockReturnValueOnce(stale.promise);
      await screen.windowFocus(false);
      await screen.windowFocus(true);
      await screen.windowFocus(false);
      await act(async () => stale.resolve(resumed));
      expect(screen.container.querySelector("[data-cover]")).not.toBeNull();
      expect(mocks.cancel).not.toHaveBeenCalled();
      expect(mocks.reserve).toHaveBeenCalledOnce();
    } finally {
      await screen.dispose();
    }
  },
);

it("reconciles the exact native presentation when the viewer returns after a covered resume", async () => {
  reset();
  mocks.flags.scopedInput = true;
  mocks.flags.focusRead = true;
  const screen = setup();
  try {
    await screen.start();
    const status = { owner: mocks.selection.owner, phase: "ready" };
    const active = { ...status, input: { state: "active", generation: 1 } } as const;
    await screen.emit(active);

    // Another route covers Terminal while the app backgrounds and resumes.
    await screen.blur();
    await screen.appState("background");
    await screen.appState("active");
    // The delayed Android blur lands after the native resume: it raises the
    // minimum generation, and both focus reconciliations exit on the cover.
    await screen.windowFocus(false);
    await screen.windowFocus(true);
    expect(mocks.readInput).not.toHaveBeenCalled();

    // Returning restores the viewer. The stale minimum must be revalidated
    // against the exact native presentation instead of covering input forever.
    mocks.readInput.mockResolvedValueOnce(active);
    await screen.focus();
    expect(mocks.readInput).toHaveBeenCalledWith(status.owner);
    expect(screen.container.querySelector("[data-cover]")).toBeNull();
  } finally {
    await screen.dispose();
  }
});

it("ends honestly when native ends the kept owner and never reopens it", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.appState("background");
    // A lock (or the suspension bound) ends the owner natively; the phone side
    // must not pretend it survived or silently start another one.
    await screen.emit({ owner: mocks.selection.owner, phase: "closed" });
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).not.toHaveBeenCalled();
    expect(screen.container.querySelector("[data-terminal-surface]")).toBeNull();
    await screen.appState("active");
    expect(screen.container.textContent).toContain("The terminal closed.");
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("asks before an explicit end, then cancels exactly once, navigates and releases", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.press("End terminal");
    // Nothing is retired until the deliberate confirmation.
    expect(lastConfirm()).toMatchObject({
      title: "End terminal?",
      confirmText: "End terminal",
      destructive: true,
    });
    expect(mocks.hold).toHaveBeenCalledTimes(1);
    expect(mocks.hold.mock.calls[0]?.[2]).toBe(true);
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(mocks.goBack).not.toHaveBeenCalled();
    await confirmDialog();
    expect(mocks.hold).toHaveBeenLastCalledWith(
      mocks.selection.owner,
      mocks.hold.mock.calls[0]?.[1],
      false,
    );
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
    expect(mocks.cancel).toHaveBeenCalledWith(mocks.selection.owner);
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
    expect(mocks.keepAwakeDeactivate).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("opens Terminal options from its own trigger and keeps End separate", async () => {
  reset();
  fontMenu.withItems = true;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const menuNode = screen.container.querySelector('[data-menu][aria-label="Terminal options"]');
    const trailing = [
      ...screen.container.querySelectorAll(
        '[aria-label="End terminal"], [aria-label="Terminal options"]',
      ),
    ].map((node) => node.getAttribute("aria-label"));
    if (isAndroid) {
      // Android dispatch walks children last-to-first: options is last in the
      // trailing row, and an overlay Pressable (not the anchor) owns the press.
      expect(menuNode).toBeNull();
      expect(trailing).toEqual(["End terminal", "Terminal options"]);
      await screen.press("Terminal options");
      expect(optionsMenu.show).toHaveBeenCalledOnce();
      expect(mocks.confirm).not.toHaveBeenCalled();
    } else {
      // iOS keeps the native UIMenu on the anchor; it has no imperative show().
      expect(menuNode).not.toBeNull();
      expect(trailing).toEqual(["Terminal options", "End terminal"]);
      expect(optionsMenu.show).not.toHaveBeenCalled();
    }
    // End is its own target: pressing it never opens the menu.
    await screen.press("End terminal");
    expect(lastConfirm().title).toBe("End terminal?");
    expect(optionsMenu.show).toHaveBeenCalledTimes(isAndroid ? 1 : 0);
  } finally {
    fontMenu.withItems = false;
    await screen.dispose();
  }
});

it("cancels a terminal that has not opened without a confirmation", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    // Connecting is not usable yet: the control already says Cancel terminal.
    await screen.press("Cancel terminal");
    expect(mocks.confirm).not.toHaveBeenCalled();
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("explains that dismissing the route ends a ready terminal", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    const event = await removeRoute();
    expect(event.preventDefault).toHaveBeenCalledTimes(1);
    expect(lastConfirm()).toMatchObject({
      title: "Leave terminal?",
      cancelText: "Stay",
      confirmText: "Leave and end",
      destructive: true,
    });
    expect(lastConfirm().message).toContain("ends this Terminal session");
    expect(mocks.navigation.dispatch).not.toHaveBeenCalled();
    expect(mocks.cancel).not.toHaveBeenCalled();
    await confirmDialog();
    // The confirmed removal is dispatched exactly as the navigator sent it.
    expect(mocks.navigation.dispatch).toHaveBeenCalledWith(event.data.action);
    // Dispatching is not dismissing: the navigator has not removed the route,
    // so its owner stays reserved and its surface stays mounted.
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);
  } finally {
    await screen.dispose();
  }
});

it("holds the foreground bound while a leave confirmation is pending, then releases it", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await removeRoute();
    // The dialog is an app window, not a leave: native must not run the 120s
    // bound under a pending answer.
    expect(mocks.hold).toHaveBeenCalledTimes(1);
    const call = mocks.hold.mock.calls[0] as [string, number, boolean] | undefined;
    expect(call?.[0]).toBe(mocks.selection.owner);
    expect(typeof call?.[1]).toBe("number");
    expect(call?.[2]).toBe(true);
    // Stay keeps the Terminal: the exact opening ends its own hold.
    await act(async () => lastConfirm().onCancel?.());
    await settle();
    expect(mocks.hold).toHaveBeenLastCalledWith(call?.[0], call?.[1], false);
    expect(mocks.hold).toHaveBeenCalledTimes(2);
    expect(mocks.navigation.dispatch).not.toHaveBeenCalled();
    expect(mocks.cancel).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

it("unmount cancels the reservation and releases the screen-on lock", async () => {
  reset();
  const screen = setup();
  await screen.start();
  await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
  await screen.dispose();
  expect(mocks.cancel).toHaveBeenCalledTimes(1);
  expect(mocks.keepAwakeDeactivate).toHaveBeenCalledTimes(1);
});

it("a reopen acquires once more for its own owner", async () => {
  reset();
  const first = setup();
  await first.start();
  await first.emit({ owner: mocks.selection.owner, phase: "ready" });
  await first.dispose();
  expect(mocks.keepAwakeDeactivate).toHaveBeenCalledTimes(1);

  const second = setup();
  try {
    await second.start();
    expect(mocks.reserve).toHaveBeenCalledTimes(2);
    // Nothing is kept awake before the session actually opens.
    expect(mocks.keepAwakeActivate).toHaveBeenCalledTimes(1);
    await second.emit({ owner: mocks.selection.owner, phase: "ready" });
    expect(mocks.keepAwakeActivate).toHaveBeenCalledTimes(2);
  } finally {
    await second.dispose();
  }
});

it("keeps the same native attachment mounted while another screen covers the route", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // A real key press goes out while the viewer is active...
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledExactlyOnceWith(mocks.selection.owner, 1, "keyboard");
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    await screen.blur();
    // A cover is not an exit: no cancel, no navigation, and the exact same
    // native surface node survives (a remount is what would wipe it).
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(mocks.goBack).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);
    expect(mocks.surfaceProps?.viewerActive).toBe(false);
    expect(mocks.surfaceProps?.selection).toBe(mocks.selection);
    // ...the affordance is gone while gated, and nothing more is sent.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
    expect(mocks.sendKey).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("places the hoisted native surface on the route's measured rect", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    // The host frame is the route's measured content rect, not the screen.
    const frame = surface?.parentElement;
    expect(frame?.style.left).toBe("6px");
    expect(frame?.style.top).toBe("100px");
    expect(frame?.style.width).toBe("320px");
    expect(frame?.style.height).toBe("480px");
  } finally {
    await screen.dispose();
  }
});

it("returns to the same owner without reserving again", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.blur();
    expect(mocks.surfaceProps?.viewerActive).toBe(false);
    await screen.focus();
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    expect(mocks.cancel).not.toHaveBeenCalled();
    // The viewer gate is what changed; the owner never did.
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(surfaceOwner()).toBe(mocks.selection.owner);
  } finally {
    await screen.dispose();
  }
});

it("resumes the same live owner when the route is handed the same Mac again", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.blur();
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      // A fresh press for the same Mac mints a new owner string; the live one
      // is resumed instead of reserving a second admission.
      params: { selection: { ...mocks.selection, owner: "terminal-owner-2" } },
    });
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(surfaceOwner()).toBe(mocks.selection.owner);
    // The route is still the owner's route even though its params object was
    // replaced, so the toolbar keeps working after the return.
    await screen.focus();
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("refuses a different Mac while the first Terminal is hidden", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.blur();
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      params: {
        selection: { macId: "FEDCBA9876543210", revision: "rev_2", owner: "terminal-owner-2" },
      },
    });
    // Never stolen: the first owner is untouched and no second one reserves.
    expect(mocks.reserve).toHaveBeenCalledTimes(1);
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(screen.container.textContent).toContain("Another Terminal is still running.");
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).not.toBeNull();
    // Back on the refusal restores the owner this route holds instead of
    // popping the one running Terminal.
    await screen.press("Back", { last: true });
    expect(mocks.goBack).not.toHaveBeenCalled();
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(screen.container.textContent).not.toContain("Another Terminal is still running.");
    expect(surfaceOwner()).toBe(mocks.selection.owner);
    // The held owner goes back into the route params, not just the picture:
    // ownsRoute() reads them, so a locally dismissed refusal would still
    // refuse every key and End for the rejected Mac.
    expect(mocks.setParams).toHaveBeenCalledWith({ selection: mocks.selection });
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      // What the navigator now delivers: the restored owner, if it was restored.
      params: { selection: mocks.top.selection },
    });
    await screen.focus();
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledTimes(1);
    await screen.press("End terminal");
    await confirmDialog();
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("system Back on the held-owner refusal restores instead of popping", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // A ready session registers its own removal guard (it asks before
    // ending); the refusal adds a second one only while it is shown.
    expect(mocks.navListeners.get("beforeRemove")?.size ?? 0).toBe(1);
    await screen.blur();
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      params: {
        selection: { macId: "FEDCBA9876543210", revision: "rev_2", owner: "terminal-owner-2" },
      },
    });
    expect(screen.container.textContent).toContain("Another Terminal is still running.");
    const listeners = mocks.navListeners.get("beforeRemove");
    expect(listeners?.size).toBe(1);
    const event = { preventDefault: vi.fn(), data: { action: { type: "GO_BACK" } } };
    act(() => {
      for (const listener of listeners!) (listener as (e: unknown) => void)(event);
    });
    await settle();
    // The route removal is blocked and the held owner is restored, exactly
    // like the visible Back button: no pop, no cancel.
    expect(event.preventDefault).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).not.toHaveBeenCalled();
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(mocks.setParams).toHaveBeenCalledTimes(1);
    expect(mocks.setParams).toHaveBeenCalledWith({ selection: mocks.selection });
    expect(screen.container.textContent).not.toContain("Another Terminal is still running.");
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      params: { selection: mocks.top.selection },
    });
    await screen.focus();
    // The refusal is gone: only the session's own removal guard remains.
    expect(mocks.navListeners.get("beforeRemove")?.size ?? 0).toBe(1);
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledTimes(1);
    await screen.press("End terminal");
    await confirmDialog();
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

it("Back asks before ending a ready owner; a held dismiss retires nothing", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    await screen.press("Back");
    // Back starts the dismissal; the removal guard holds it for an answer.
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
    expect(lastConfirm().title).toBe("Leave terminal?");
    expect(mocks.cancel).not.toHaveBeenCalled();
    await confirmDialog();
    expect(mocks.navigation.dispatch).toHaveBeenCalledTimes(1);
    // The dispatch is the request, not the removal: while the navigator has
    // not actually removed the route, the owner must survive untouched.
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);
  } finally {
    await screen.dispose();
  }
});

it("a held dismissal does not bypass the next Back", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    const held = await removeRoute();
    expect(held.preventDefault).toHaveBeenCalledTimes(1);
    await confirmDialog();
    expect(mocks.navigation.dispatch).toHaveBeenCalledWith(held.data.action);
    // The action was dispatched but the route was not removed, as when the
    // navigator skips an already-visited route or another guard holds it.
    // The confirmation must not stay armed for the next Back: that would
    // leave and end the owner unasked.
    const next = await removeRoute();
    expect(next.preventDefault).toHaveBeenCalledTimes(1);
    expect(mocks.confirm).toHaveBeenCalledTimes(2);
    expect(lastConfirm().title).toBe("Leave terminal?");
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);
  } finally {
    await screen.dispose();
  }
});

it("a status that arrives while hidden still updates state", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.blur();
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).not.toBeNull();
    await screen.focus();
    // The ready phase survived the cover and re-enables the affordance.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

it("viewerActive false gates input without ending or wiping the attachment", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // The key path works while the viewer is active...
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledExactlyOnceWith(mocks.selection.owner, 1, "keyboard");
    await screen.blur();
    expect(mocks.surfaceProps?.viewerActive).toBe(false);
    // ...and is closed while it is gated: no affordance, no new key sent.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
    expect(mocks.sendKey).toHaveBeenCalledTimes(1);
    // Gating is not a lifecycle event: nothing is cancelled or unmounted.
    expect(mocks.cancel).not.toHaveBeenCalled();
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).not.toBeNull();
    await screen.focus();
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(mocks.cancel).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

it("puts Back, the text size control, End and Keyboard on the Duo's one system rail", async () => {
  reset();
  duo.on = true;
  fontMenu.withItems = true;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const rail = screen.container.querySelector('[data-toolbar="right"]');
    expect(rail).not.toBeNull();
    // Every control is on the rail, once: no top bar title and no corner button.
    for (const label of ["Back", "End terminal", "Show keyboard"]) {
      expect(screen.container.querySelectorAll(`[aria-label="${label}"]`), label).toHaveLength(1);
      expect(rail!.querySelector(`[aria-label="${label}"]`), label).not.toBeNull();
    }
    expect(screen.container.textContent).not.toContain("Terminal");
    // The shared slot order: Back leads, the screen's actions follow, and
    // Keyboard is last at the foot. The text size control is one native
    // menu, on Android too, between Back and End.
    const order = [...rail!.querySelectorAll("button, [data-menu]")].map((item) =>
      item.getAttribute("aria-label"),
    );
    expect(order[0]).toBe("Back");
    expect(order[order.length - 1]).toBe("Show keyboard");
    expect(order.indexOf("End terminal")).toBeGreaterThan(1);
    expect(order).toContain("Terminal options");
    expect(order).not.toContain("Smaller text");
    expect(order).not.toContain("Larger text");
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledOnce();
    await screen.press("End terminal");
    await confirmDialog();
    expect(mocks.cancel).toHaveBeenCalledTimes(1);
    expect(mocks.goBack).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    duo.on = false;
    fontMenu.withItems = false;
  }
});

it("maps the text size menu and runs only an enabled Terminal options pick", async () => {
  reset();
  fontMenu.withItems = true;
  fontMenu.disabled.decrease = true;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    expect(screen.container.querySelectorAll('[aria-label="Terminal options"]')).toHaveLength(1);
    expect(screen.container.querySelector('[aria-label="Smaller text"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Larger text"]')).toBeNull();
    expect(
      optionsMenu.actions.map((action) => ({
        id: action.id,
        title: action.title,
        disabled: action.attributes?.disabled ?? false,
      })),
    ).toEqual([
      { id: "font-decrease", title: "Smaller text", disabled: true },
      { id: "font-increase", title: "Larger text", disabled: false },
    ]);
    act(() => {
      optionsMenu.onPressAction?.({ nativeEvent: { event: "font-decrease" } });
      optionsMenu.onPressAction?.({ nativeEvent: { event: "font-increase" } });
      optionsMenu.onPressAction?.({ nativeEvent: { event: "missing" } });
    });
    // A disabled item and an unknown id are ignored; the enabled action runs once.
    expect(fontMenu.onDecrease).not.toHaveBeenCalled();
    expect(fontMenu.onIncrease).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});

it("leaves the Terminal bar without a text size control when the font menu is empty", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    expect(screen.container.querySelector('[aria-label="Terminal options"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Smaller text"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Larger text"]')).toBeNull();
  } finally {
    await screen.dispose();
  }
});

it("names the Duo rail's Keyboard control for what it does in each keyboard state", async () => {
  reset();
  duo.on = true;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // Keyboard is the rail's last slot, at the foot of the bar.
    const keyboardLabel = () => {
      const buttons = [...screen.container.querySelectorAll<HTMLElement>("[data-toolbar] button")];
      return buttons[buttons.length - 1]!.getAttribute("aria-label");
    };
    expect(keyboardLabel()).toBe("Show keyboard");
    // Asked for keys with no IME (a hardware keyboard): the key row alone is up.
    await screen.press("Show keyboard");
    expect(keyboardLabel()).toBe("Close keys");
    // The IME comes up: the control hides the keyboard.
    await act(async () => ime.set({ isVisible: true, height: 300 }));
    expect(keyboardLabel()).toBe("Hide keyboard");
  } finally {
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    await screen.dispose();
    duo.on = false;
  }
});

it("keeps the top bar and the corner Keyboard off the Duo", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // Not a Duo: no system rail is drawn at all.
    expect(screen.container.querySelector("[data-toolbar]")).toBeNull();
    expect(screen.container.textContent).toContain("Terminal");
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

it("reserves the Duo band once on the live Terminal and clears the IME above it", async () => {
  reset();
  duo.on = true;
  mocks.safe.right = 84;
  mocks.safe.bottom = 34;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // The measured terminal slot is the content wrapper: one reservation,
    // with no extra gutter beside the rail.
    const slot = () =>
      [...screen.container.querySelectorAll<HTMLElement>("div")].find(
        (element) => element.style.marginRight !== "" && element.style.paddingBottom !== "",
      )!;
    expect(slot().style.marginRight).toBe("84px");
    // The host draws exactly the measured slot; the rail is not charged twice.
    const host = [...screen.container.querySelectorAll<HTMLElement>("div")].find(
      (element) => element.style.position === "absolute" && element.style.width === "320px",
    )!;
    expect([host.style.left, host.style.top, host.style.width, host.style.height]).toEqual([
      "6px",
      "100px",
      "320px",
      "480px",
    ]);
    expect(slot().style.paddingBottom).toBe("34px");
    // Keys-only: the row sits on the home indicator (34 + the 57 pt row).
    await screen.press("Show keyboard");
    expect(slot().style.paddingBottom).toBe("91px");
    // The IME owns the bottom, and the key row stacks above it.
    await act(async () => ime.set({ isVisible: true, height: 300 }));
    expect(slot().style.paddingBottom).toBe("357px");
    // With 70 dp above the IME after the top inset, only the grid fits.
    // Dropping the key row must leave Hide on the rail and the editor active.
    mocks.window.height = 360;
    mocks.safe.top = 24;
    await act(async () => ime.set({ isVisible: true, height: 266 }));
    expect(slot().style.paddingBottom).toBe("266px");
    mocks.measure = (callback) => callback(6, 24, 316, 70);
    act(() => mocks.onLayout?.());
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    await screen.press("Hide keyboard");
    expect(mocks.sendKey).toHaveBeenLastCalledWith(mocks.selection.owner, 2, "keyboard");
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    expect(slot().style.paddingBottom).toBe("34px");
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
    mocks.window.height = 915;
    await act(async () => ime.set({ isVisible: true, height: 300 }));
    // Suspended input is not a reason to let the terminal run under the IME.
    await screen.blur();
    expect(slot().style.paddingBottom).toBe("300px");
    // The system bar decides its band: a narrow safe area reserves only itself.
    mocks.safe.right = 47;
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    expect(slot().style.marginRight).toBe("47px");
  } finally {
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    await screen.dispose();
    duo.on = false;
  }
});

it("reserves the Duo band once on the refused Terminal and still dismisses it", async () => {
  reset();
  duo.on = true;
  mocks.safe.right = 84;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    await screen.blur();
    await screen.rerender({
      key: "route-1",
      name: "HomeTerminal",
      params: {
        selection: { macId: "FEDCBA9876543210", revision: "rev_2", owner: "terminal-owner-2" },
      },
    });
    expect(screen.container.textContent).toContain("Another Terminal is still running.");
    // The refusal's Back rail reserves the same single system band, 84 pt.
    const refusal = [...screen.container.querySelectorAll<HTMLElement>("div")].find(
      (element) =>
        element.style.marginRight !== "" &&
        element.textContent?.includes("Another Terminal is still running."),
    )!;
    expect(refusal.style.marginRight).toBe("84px");
    // The refusal is still a way out: Back restores the owner it holds.
    await screen.press("Back", { last: true });
    expect(screen.container.textContent).not.toContain("Another Terminal is still running.");
    expect(mocks.setParams).toHaveBeenCalledWith({ selection: mocks.selection });
  } finally {
    await screen.dispose();
    duo.on = false;
  }
});

it("names this device as the cause when the terminal module is unavailable", async () => {
  reset();
  mocks.flags.bridge = false;
  const screen = setup();
  try {
    await screen.start();
    expect(screen.container.textContent).toContain("Terminal isn’t available on this version.");
    // The missing native module is a fact about this device, not the Mac.
    expect(screen.container.textContent).toContain("Update AppShare on this device and try again.");
    expect(screen.container.textContent).not.toContain("both devices");
  } finally {
    await screen.dispose();
  }
});

it("does not blame the installed version when the native session reports unavailable", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "unavailable" });
    expect(screen.container.textContent).toContain("Terminal isn’t available right now.");
    expect(screen.container.textContent).toContain("Try again in a moment.");
    // Route acquisition, renderer and host failures all report this phase:
    // none of them is evidence that this build is missing the Terminal.
    expect(screen.container.textContent).not.toContain("Update AppShare");
    expect(screen.container.textContent).not.toContain("version");
  } finally {
    await screen.dispose();
  }
});

it("keeps two complete rows and one Dismiss above the IME on a short Galaxy window", async () => {
  reset();
  fontMenu.withItems = true;
  // The cover in landscape with a 224 dp IME: no room for header, key row and
  // the native grid's two rows together.
  mocks.window.width = 840;
  mocks.window.height = 360;
  mocks.measure = (callback) => callback(6, 75, 828, 465);
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    // Keyboard closed: the corner control is the only keyboard affordance.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
    expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).toBeNull();

    await act(async () => ime.set({ isVisible: true, height: 224 }));
    // The key row gives way to the two-row grid; Dismiss, Back, the one text
    // size menu and End stay reachable, and the corner control does not double
    // the Hide target.
    expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).not.toBeNull();
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
    for (const label of ["Back", "Terminal options", "End terminal"]) {
      expect(screen.container.querySelectorAll(`[aria-label="${label}"]`), label).toHaveLength(1);
    }
    expect(screen.container.querySelector('[aria-label="Smaller text"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Larger text"]')).toBeNull();
    // One native attachment, still admitted, and no second reservation.
    expect(screen.container.querySelectorAll("[data-terminal-surface]")).toHaveLength(1);
    expect(mocks.reserve).toHaveBeenCalledTimes(1);

    await screen.press("Dismiss keyboard");
    expect(mocks.sendKey).toHaveBeenLastCalledWith(
      mocks.selection.owner,
      expect.any(Number),
      "keyboard",
    );
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    // The row is available again, so Dismiss returns to it.
    expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();

    // Back still asks before leaving the live shell.
    await screen.press("Back");
    expect(lastConfirm().title).toBe("Leave terminal?");
  } finally {
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    await screen.dispose();
    fontMenu.withItems = false;
  }
});

it("masks an empty rect and keeps the grid on one pane of a bent display", async () => {
  reset();
  mocks.window.width = 712;
  mocks.window.height = 844;
  mocks.measure = (callback) => callback(0, 87, 712, 700);
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    const frame = surface!.parentElement as HTMLElement;
    const rect = () => [frame.style.left, frame.style.top, frame.style.width, frame.style.height];
    expect(rect()).toEqual(["0px", "87px", "712px", "700px"]);
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).toBeNull();

    // Tabletop: the grid keeps to the upper pane, never across the crease.
    act(() =>
      hinge.emit?.(null, {
        orientation: "horizontal",
        x: 0,
        y: 420,
        width: 712,
        height: 8,
      }),
    );
    expect(rect()).toEqual(["0px", "87px", "712px", "333px"]);

    // Book: one page, the wider right one, so no line straddles the crease.
    act(() =>
      hinge.emit?.(null, {
        orientation: "vertical",
        x: 352,
        y: 0,
        width: 8,
        height: 844,
      }),
    );
    expect(rect()).toEqual(["360px", "87px", "352px", "700px"]);

    // A transient sliver must not resize the native grid across the fold.
    mocks.measure = (callback) => callback(0, 87, 712, 10);
    act(() => mocks.onLayout?.());
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
    expect(rect()).toEqual(["360px", "87px", "352px", "700px"]);
    mocks.measure = (callback) => callback(0, 87, 712, 700);
    act(() => mocks.onLayout?.());

    // Flattening restores the whole measured rect.
    act(() => hinge.emit?.(null, null));
    expect(rect()).toEqual(["0px", "87px", "712px", "700px"]);

    // An empty measurement cannot expose the previous picture: the same
    // native attachment stays, covered, and a fresh rect uncovers it.
    mocks.measure = (callback) => callback(0, 87, 0, 0);
    act(() => mocks.onLayout?.());
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
    // The native editor is suspended with the picture, so no IME text or
    // hardware key can still reach the Mac from behind the mask.
    expect(mocks.surfaceProps?.viewerActive).toBe(false);
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);

    mocks.measure = (callback) => callback(0, 87, 712, 500);
    act(() => mocks.onLayout?.());
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(rect()).toEqual(["0px", "87px", "712px", "500px"]);
  } finally {
    await screen.dispose();
  }
});

it.skipIf(!isAndroid)(
  "drops the key row before two rows the native canvas would clip",
  async () => {
    reset();
    fontMenu.withItems = true;
    appearance.terminalFontSize = 10.5;
    // A Galaxy cover in landscape with a 224 dp IME: the compact header and
    // the key row leave no room for the native grid's two rows at a 10.5 font.
    // The key row must yield instead of keeping a grid that clips its second
    // row.
    mocks.window.width = 840;
    mocks.window.height = 360;
    mocks.measure = (callback) => callback(6, 75, 828, 120);
    const screen = setup();
    try {
      await screen.start();
      await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
      expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).toBeNull();
      await act(async () => ime.set({ isVisible: true, height: 224 }));
      // The row is gone; Dismiss, Back and End stay reachable.
      expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).not.toBeNull();
      expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
      expect(screen.container.querySelector('[aria-label="Back"]')).not.toBeNull();
      expect(screen.container.querySelector('[aria-label="End terminal"]')).not.toBeNull();
      // One native attachment, still admitted, and no second reservation.
      expect(screen.container.querySelectorAll("[data-terminal-surface]")).toHaveLength(1);
      expect(mocks.reserve).toHaveBeenCalledTimes(1);
    } finally {
      await act(async () => ime.set({ isVisible: false, height: 0 }));
      await screen.dispose();
      fontMenu.withItems = false;
    }
  },
);

it("re-measures when only the parent origin moves (180° rotation)", async () => {
  reset();
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const frame = () =>
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`)
        ?.parentElement;
    expect(frame()?.style.left).toBe("6px");
    // Same window width and height; only the insets swap, which moves the
    // margin wrapper and never the area's own layout.
    mocks.measure = (callback) => callback(0, 100, 320, 480);
    await screen.insets({ top: 59, bottom: 21, left: 0, right: 59 });
    expect(frame()?.style.left).toBe("0px");
  } finally {
    await screen.dispose();
  }
});

it("suspends native and key input under an unusable clipped mask", async () => {
  reset();
  mocks.window.width = 840;
  mocks.window.height = 360;
  mocks.measure = (callback) => callback(6, 75, 828, 465);
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const surface = screen.container.querySelector(
      `[data-terminal-surface="${mocks.selection.owner}"]`,
    );
    expect(surface).not.toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();

    // Tabletop crease 10 dp from the top: the clipped pane cannot hold the
    // native grid's two rows, so the mask covers it and suspends the editor.
    act(() =>
      hinge.emit?.(null, { orientation: "horizontal", x: 0, y: 10, width: 840, height: 8 }),
    );
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(false);
    // No key control survives the mask, so nothing can be sent to the Mac.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).toBeNull();
    expect(screen.container.querySelector('[aria-label="Dismiss keyboard"]')).toBeNull();
    // The owner, its attachment and its admission are untouched.
    expect(
      screen.container.querySelector(`[data-terminal-surface="${mocks.selection.owner}"]`),
    ).toBe(surface);
    expect(mocks.reserve).toHaveBeenCalledOnce();
    expect(mocks.cancel).not.toHaveBeenCalled();

    // Flattening removes the crease, but 33 dp is still one nominal row plus
    // the Android clip, not the two complete rows both native grids floor at.
    act(() => hinge.emit?.(null, null));
    mocks.measure = (callback) => callback(0, 87, 712, 33);
    act(() => mocks.onLayout?.());
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(false);

    // Two complete rows fit: input is restored, not re-admitted.
    mocks.measure = (callback) => callback(0, 87, 712, 50);
    act(() => mocks.onLayout?.());
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
    expect(mocks.reserve).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});

it.skipIf(!isAndroid)(
  "budgets the renderer's real cell height, not the 1.35 em estimate",
  async () => {
    reset();
    appearance.terminalFontSize = 10.5;
    mocks.window.width = 412;
    mocks.window.height = 915;
    // Two estimated 15 dp rows plus the 16 dp canvas clip clear here, but
    // Meslo at 10.5 sp with font scale 1.5 on a 2x display draws 22.5 dp rows:
    // two of them plus the clip need 61 dp.
    mocks.measure = (callback) => callback(0, 87, 412, 46);
    const screen = setup();
    try {
      await screen.start();
      await screen.emit({
        owner: mocks.selection.owner,
        phase: "ready",
        input: { state: "active", generation: 1 },
        cellHeight: 22.5,
      });
      expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
      expect(mocks.surfaceProps?.viewerActive).toBe(false);

      // The exact native floor: two 22.5 dp rows plus 16 dp of canvas padding.
      mocks.measure = (callback) => callback(0, 87, 412, 61);
      act(() => mocks.onLayout?.());
      expect(screen.container.querySelector('[data-testid="terminal-mask"]')).toBeNull();
      expect(mocks.surfaceProps?.viewerActive).toBe(true);
    } finally {
      await screen.dispose();
    }
  },
);

it("a mask that hides the IME never reopens it by itself", async () => {
  reset();
  appearance.terminalFontSize = 10.5;
  // A short window under a tall IME: no room for two real rows while the
  // keyboard is up, so the mask gates the viewer and the native editor resigns.
  mocks.window.width = 360;
  mocks.window.height = 360;
  mocks.measure = (callback) => callback(0, 64, 360, 296);
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({
      owner: mocks.selection.owner,
      phase: "ready",
      input: { state: "active", generation: 1 },
      cellHeight: 22.5,
    });
    expect(mocks.surfaceProps?.viewerActive).toBe(true);

    await act(async () => ime.set({ isVisible: true, height: 260 }));
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).not.toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(false);

    // The gated viewer is what hides the IME; the hide clears the mask, and
    // nothing may ask the keyboard back on that path.
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    expect(screen.container.querySelector('[data-testid="terminal-mask"]')).toBeNull();
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
    expect(mocks.sendKey).not.toHaveBeenCalled();
    expect(mocks.sendScopedKey).not.toHaveBeenCalled();
    expect(surfaceOwner()).toBe(mocks.selection.owner);

    // The explicit reopen is still there and still the only way back.
    expect(screen.container.querySelector('[aria-label="Show keyboard"]')).not.toBeNull();
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledWith(
      mocks.selection.owner,
      expect.any(Number),
      "keyboard",
    );
  } finally {
    await act(async () => ime.set({ isVisible: false, height: 0 }));
    await screen.dispose();
  }
});

it("keeps the keyboard trigger and the grid stable when the corner row cannot fit", async () => {
  reset();
  appearance.terminalFontSize = 10.5;
  // 100 dp of Terminal fits the 61 dp two-row floor but not the 48 dp Show
  // keyboard row. If that row takes the space the mask is judged on, showing
  // it masks the grid, the mask removes the row, and the row returns forever.
  mocks.window.width = 412;
  mocks.window.height = 175;
  const screen = setup();
  // What the mounted layout really gets: the corner row takes its 48 dp only
  // while it is the short row in the measured column; the header row is taller.
  mocks.measure = (callback) => {
    const button = screen.container.querySelector('[aria-label="Show keyboard"]');
    const row = button?.parentElement as HTMLElement | null | undefined;
    const cornerRow = row?.style.minHeight === "48px";
    callback(0, 0, 412, cornerRow ? 52 : 100);
  };
  try {
    await screen.start();
    await screen.emit({
      owner: mocks.selection.owner,
      phase: "ready",
      input: { state: "active", generation: 1 },
      // Two rows plus the Android canvas clip, or two plain rows on iOS.
      cellHeight: isAndroid ? 22.5 : 30.5,
    });
    for (let cycle = 0; cycle < 4; cycle += 1) {
      act(() => mocks.onLayout?.());
      await settle();
      expect(
        screen.container.querySelector('[data-testid="terminal-mask"]'),
        `mask cycle ${cycle}`,
      ).toBeNull();
      expect(
        screen.container.querySelector('[aria-label="Show keyboard"]'),
        `trigger cycle ${cycle}`,
      ).not.toBeNull();
    }
    // Reachable and safe: the trigger still sends the keyboard key and the
    // grid under it stays live, never masked by the row it asked for.
    await screen.press("Show keyboard");
    expect(mocks.sendKey).toHaveBeenCalledOnce();
    expect(mocks.sendKey).toHaveBeenLastCalledWith(mocks.selection.owner, 1, "keyboard");
    expect(mocks.surfaceProps?.viewerActive).toBe(true);
  } finally {
    await screen.dispose();
  }
});

it("fills the screen edge to edge on a folded and an unfolded phone", async () => {
  // The cover and the inner display differ only in width: the grid still owns
  // the whole safe column, the corner key row below it is Terminal-colored
  // chrome rather than a gray band over the screen background, and the native
  // surface keeps one readable text margin of its own.
  for (const width of [412, 800]) {
    reset();
    mocks.window.width = width;
    const screen = setup();
    try {
      await screen.start();
      await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
      const slot = [...screen.container.querySelectorAll<HTMLElement>("div")].find(
        (element) => element.style.marginRight !== "" && element.style.paddingBottom !== "",
      )!;
      expect(slot.style.marginLeft, `${width} dp left gutter`).toBe("0px");
      expect(slot.style.marginRight, `${width} dp right gutter`).toBe("0px");
      // The readable margin belongs to the renderer itself, in every posture.
      expect(mocks.surfaceProps?.contentInsetLeft, `${width} dp text inset`).toBe(10);
      expect(mocks.surfaceProps?.contentInsetTop, `${width} dp top text inset`).toBe(10);
      const row = screen.container.querySelector('[aria-label="Show keyboard"]')
        ?.parentElement as HTMLElement | null;
      expect(row?.style.minHeight, `${width} dp key row`).toBe("48px");
      // react-dom normalizes the hex color; either form is the same fill.
      expect(["#000000", "rgb(0, 0, 0)"], `${width} dp key row fill`).toContain(
        row?.style.backgroundColor,
      );
    } finally {
      await screen.dispose();
    }
  }
});

it("reserves each safe-area side on the wrapper and the text margins in the surface", async () => {
  // The three window obstructions are separate sources: the capsule side, the
  // Duo rail side and the home indicator each keep their own edge, never one
  // symmetric padding, and the renderer adds its readable margins inside them.
  reset();
  mocks.safe.left = 59;
  mocks.safe.right = 84;
  mocks.safe.bottom = 34;
  const screen = setup();
  try {
    await screen.start();
    await screen.emit({ owner: mocks.selection.owner, phase: "ready" });
    const slot = [...screen.container.querySelectorAll<HTMLElement>("div")].find(
      (element) => element.style.marginRight !== "" && element.style.paddingBottom !== "",
    )!;
    expect(slot.style.marginLeft).toBe("59px");
    expect(slot.style.marginRight).toBe("84px");
    expect(slot.style.paddingBottom).toBe("34px");
    // Text and selection start from the renderer's own insets, not the wrapper:
    // one margin on the leading edge and one on the top, each applied alone.
    expect(mocks.surfaceProps?.contentInsetLeft).toBe(10);
    expect(mocks.surfaceProps?.contentInsetTop).toBe(10);
  } finally {
    await screen.dispose();
  }
});
