// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * Regression pins for the Neon rail (spec §3–§5): the exact item set and order per
 * device grammar, grant gating that disables but never removes, and the bar's
 * geometry. A red pin is a spec change needing sign-off or a real regression.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));

/** Round chrome buttons shrink through Animated.timing; the pins assert order and presence. */
const press = vi.hoisted(() => {
  class Value {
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
    Value,
    timing: vi.fn((value: Value, config: { toValue: number; duration: number }) => ({
      start: () => value.setValue(config.toValue),
    })),
  };
});

const dismissCapture = vi.hoisted(() => ({
  start: null as null | (() => boolean),
  release: null as null | (() => void),
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios", select: (options: { ios?: unknown }) => options.ios },
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove: () => {} }),
  },
  Animated: {
    createAnimatedComponent: <T,>(component: T) => component,
    Value: press.Value,
    timing: press.timing,
  },
  Easing: { out: (easing: unknown) => easing, quad: "quad" },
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
  AccessibilityInfo: {
    isReduceMotionEnabled: async () => false,
    addEventListener: () => ({ remove: () => {} }),
  },
  View: ({
    children,
    style,
    testID,
    accessibilityRole,
    accessibilityLabel,
    onStartShouldSetResponder,
    onResponderRelease,
  }: {
    children?: ReactNode;
    style?: unknown;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    onStartShouldSetResponder?: () => boolean;
    onResponderRelease?: () => void;
  }) => {
    if (typeof onStartShouldSetResponder === "function")
      dismissCapture.start = onStartShouldSetResponder;
    if (typeof onResponderRelease === "function") dismissCapture.release = onResponderRelease;
    return (
      <div
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        data-testid={testID}
        data-style={JSON.stringify(style ?? null)}
      >
        {children}
      </div>
    );
  },
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  Pressable: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
    accessibilityValue,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean; selected?: boolean };
    accessibilityValue?: { text?: string };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-checked={accessibilityState?.checked}
      aria-selected={accessibilityState?.selected}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-valuetext={accessibilityValue?.text}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string; android: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
  ),
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    className,
    fallbackClassName,
    accessibilityRole,
    accessibilityLabel,
    testID,
  }: {
    children?: ReactNode;
    style?: unknown;
    className?: string;
    fallbackClassName?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    testID?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-testid={testID}
      data-class={[fallbackClassName, className].filter(Boolean).join(" ")}
      data-style={JSON.stringify(style ?? null)}
    >
      {children}
    </div>
  ),
}));
vi.mock("../../components/ui/Menu", () => ({
  Menu: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));
// MirrorChromeSurface imports the native sheet and safe-area hooks for its
// Android help sheet; this suite never mounts them, so stand them in.
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    children,
    accessibilityLabel,
    accessibilityState,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));

/** The system bar's items are UIKit bar buttons; here each one draws as a labelled button. */
vi.mock("../../components/ui/Toolbar", () => ({
  Toolbar: Object.assign(
    (props: { readonly children?: ReactNode; readonly placement?: string }) => (
      <div data-placement={props.placement}>{props.children}</div>
    ),
    {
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
      Spacer: (props: { readonly flexible?: boolean }) => (
        <span data-spacer={props.flexible ? "flexible" : "fixed"} />
      ),
      Menu: Object.assign(
        (props: {
          readonly accessibilityLabel?: string;
          readonly title?: string;
          readonly children?: ReactNode;
        }) => (
          <>
            <button aria-label={props.accessibilityLabel ?? props.title} />
            {props.children}
          </>
        ),
        {
          Action: (props: { readonly children?: ReactNode; readonly onPress?: () => void }) => (
            <button onClick={props.onPress}>{props.children}</button>
          ),
        },
      ),
      MenuAction: (props: { readonly children?: ReactNode; readonly onPress?: () => void }) => (
        <button onClick={props.onPress}>{props.children}</button>
      ),
    },
  ),
}));
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));

import { MirrorDismissLayer, MirrorKeyStrip, MirrorTopBar } from "./MirrorChromeSurface";
import { MirrorSystemBar } from "./MirrorSystemBar";
import { deriveMirrorChrome } from "./mirrorChrome.ts";

const noop = () => {};

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  dismissCapture.start = null;
  dismissCapture.release = null;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  await act(async () => root.render(node));
  return {
    container,
    buttons() {
      return [...container.querySelectorAll<HTMLButtonElement>("button[aria-label]")];
    },
    labels() {
      return this.buttons().map((button) => button.getAttribute("aria-label")!);
    },
    button(label: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

const railActions = {
  displayName: "Studio Display",
  displayDisabled: false,
  onOpenDisplay: noop,
  onDisconnect: noop,
  onHelp: noop,
  helpVisible: true,
  menu: [{ key: "reset", label: "Reset zoom", onPress: noop }],
};

const fullKeyboard = { checked: false, disabled: false, onToggle: noop };
const fullInputMode = {
  mode: "directTouch" as const,
  disabled: false,
  onSelect: noop,
};

test("the rail keeps its exact item set and order per device grammar", async () => {
  const rows = [
    {
      grammar: "system side bar",
      node: (
        <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />
      ),
      // Disconnect leads at the top, the session actions follow, then Keyboard
      // and More close the rail at the foot.
      expected: [
        "Disconnect",
        "Open display options",
        "Switch to Trackpad",
        "Show keyboard",
        "More options",
      ],
    },
    {
      grammar: "galaxy/ipad horizontal top rail",
      node: (
        <MirrorTopBar
          {...railActions}
          rect={{ x: 0, y: 32, width: 390, height: 52 }}
          keyboard={fullKeyboard}
          inputMode={fullInputMode}
        />
      ),
      // Same set; the horizontal grammar holds Keyboard in the bar (left of
      // Help) instead of pinning it at a foot.
      expected: [
        "Disconnect",
        "Open display options",
        "Switch to Trackpad",
        "Show keyboard",
        "Gestures and help",
        "More options",
      ],
    },
  ];
  for (const row of rows) {
    const view = await render(row.node);
    try {
      expect(view.labels(), row.grammar).toEqual(row.expected);
    } finally {
      await view.dispose();
    }
  }
});

test("the Share Source control keeps one rail glyph and names its active mode", async () => {
  const withMatch = await render(
    <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />,
  );
  try {
    // Match is a row inside Share Source: the rail never grows a second glyph.
    expect(withMatch.button("Match this device")).toBeNull();
    expect(withMatch.labels()).toEqual([
      "Disconnect",
      "Open display options",
      "Switch to Trackpad",
      "Show keyboard",
      "More options",
    ]);
  } finally {
    await withMatch.dispose();
  }
  const modes = [
    { source: undefined, icon: "desktopcomputer", label: "Open display options" },
    { source: "match" as const, icon: "iphone", label: "Open display options, Matched Display" },
    { source: "window" as const, icon: "macwindow", label: "Open display options, App Window" },
  ];
  for (const mode of modes) {
    const view = await render(
      <MirrorSystemBar
        {...railActions}
        shown
        shareSource={mode.source}
        keyboard={null}
        inputMode={null}
      />,
    );
    try {
      const control = view.container.querySelector<HTMLButtonElement>(
        `button[aria-label="${mode.label}"]`,
      );
      expect(control, mode.label).not.toBeNull();
      expect(control!.dataset.icon, mode.label).toBe(mode.icon);
    } finally {
      await view.dispose();
    }
  }
});

test("the system side bar is one trailing group with no spacer items", async () => {
  const view = await render(
    <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />,
  );
  try {
    // The spec forbids manual spacers: the group is the system's own layout,
    // and UIKit owns its frame inside the safe area.
    expect(view.container.querySelectorAll("[data-spacer]")).toHaveLength(0);
    const groups = [...view.container.querySelectorAll("[data-placement]")];
    expect(groups.map((group) => group.getAttribute("data-placement"))).toEqual(["right"]);
    const labels = view.labels();
    expect(labels[0]).toBe("Disconnect");
    expect(labels[labels.length - 1]).toBe("More options");
  } finally {
    await view.dispose();
  }
});

test("without a grant Keyboard and Input disable but stay; a grant enables them", async () => {
  const onKeyboard = vi.fn();
  const onInput = vi.fn();
  const onKey = vi.fn();

  // Without a grant: every rail control is drawn, disabled, and refuses.
  const locked = await render(
    <>
      <MirrorSystemBar
        {...railActions}
        shown
        keyboard={{ checked: false, disabled: true, onToggle: onKeyboard }}
        inputMode={{ mode: "directTouch", disabled: true, onSelect: onInput }}
      />
      <MirrorKeyStrip rect={{ x: 0, y: 748, width: 390, height: 48 }} disabled onPress={onKey} />
    </>,
  );
  try {
    const keyboard = locked.button("Show keyboard")!;
    expect(keyboard.disabled).toBe(true);
    const railToggle = locked.button("Switch to Trackpad")!;
    expect(railToggle.disabled).toBe(true);
    const stripKeys = [
      ...locked.container.querySelectorAll('[aria-label="Key row"] button'),
    ] as HTMLButtonElement[];
    expect(stripKeys.length).toBeGreaterThan(0);
    for (const key of stripKeys) expect(key.disabled).toBe(true);
    await act(async () => {
      keyboard.click();
      railToggle.click();
    });
    expect(onKeyboard).not.toHaveBeenCalled();
    expect(onInput).not.toHaveBeenCalled();
    expect(onKey).not.toHaveBeenCalled();
  } finally {
    await locked.dispose();
  }

  // With a grant: the same elements enable and act.
  const granted = await render(
    <>
      <MirrorSystemBar
        {...railActions}
        shown
        keyboard={{ checked: false, disabled: false, onToggle: onKeyboard }}
        inputMode={{ mode: "directTouch", disabled: false, onSelect: onInput }}
      />
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled={false}
        onPress={onKey}
      />
    </>,
  );
  try {
    expect(granted.button("Show keyboard")!.disabled).toBe(false);
    expect(granted.button("Switch to Trackpad")!.disabled).toBe(false);
    await act(async () => {
      granted.button("Show keyboard")!.click();
      granted.button("Switch to Trackpad")!.click();
    });
    expect(onKeyboard).toHaveBeenCalledTimes(1);
    expect(onInput).toHaveBeenCalledWith("touchpad");
  } finally {
    await granted.dispose();
  }
});

test("an outside tap closes the menu and sends no native input", async () => {
  const onDismiss = vi.fn();
  const sendNativeInput = vi.fn();
  const view = await render(
    <>
      <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={onDismiss} />
      <button aria-label="native-picture" onClick={sendNativeInput} />
    </>,
  );
  try {
    // The layer covers the window and claims the touch, so nothing beneath
    // sees a down/up/click.
    const layer = view.container.querySelector('[data-testid="mirror-menu-scrim"]')!;
    expect(JSON.parse(layer.getAttribute("data-style") ?? "{}")).toMatchObject({
      position: "absolute",
      left: 0,
      right: 0,
      top: 0,
      bottom: 0,
    });
    expect(dismissCapture.start).not.toBeNull();
    expect(dismissCapture.start!()).toBe(true);
    // Release dismisses exactly once; the native path behind stays silent.
    expect(dismissCapture.release).not.toBeNull();
    await act(async () => dismissCapture.release!());
    expect(onDismiss).toHaveBeenCalledTimes(1);
    expect(sendNativeInput).not.toHaveBeenCalled();
    expect(view.button("native-picture")).not.toBeNull();
  } finally {
    await view.dispose();
  }
});

test("the menu's scrim dims the picture it covers", async () => {
  // On a wide inner screen the More panel can cover most of the picture: the
  // dim is what says the picture behind it is not interactive.
  const view = await render(<MirrorDismissLayer testID="mirror-menu-scrim" dim onDismiss={noop} />);
  try {
    const layer = view.container.querySelector('[data-testid="mirror-menu-scrim"]')!;
    expect(JSON.parse(layer.getAttribute("data-style") ?? "{}")).toMatchObject({
      backgroundColor: "rgba(0,0,0,0.45)",
    });
  } finally {
    await view.dispose();
  }
});

test("the system side bar floats and the picture keeps off the fold", () => {
  // The bar's column is part of the stage's own safe area; the left inset differs.
  const stageSafe = { top: 32, bottom: 20, left: 12, right: 64 };
  const cases = [
    { posture: "open landscape", window: { width: 1350, height: 900 }, fold: null, ime: 0 },
    { posture: "small window", window: { width: 841, height: 673 }, fold: null, ime: 0 },
    { posture: "book, fold active", window: { width: 1350, height: 900 }, fold: 671, ime: 0 },
    { posture: "keyboard up", window: { width: 1350, height: 900 }, fold: null, ime: 400 },
  ];
  for (const entry of cases) {
    const { width, height } = entry.window;
    const chrome = deriveMirrorChrome({
      window: entry.window,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      platform: "ios",
      hinge:
        entry.fold === null
          ? null
          : {
              orientation: "vertical",
              bent: true,
              rect: { x: entry.fold, y: 0, width: 8, height },
            },
      keyboardReservedHeight: entry.ime,
      metrics: {
        ...entry.window,
        safeArea: stageSafe,
        hasHinge: true,
        horizontalSizeClass: "regular",
        verticalBarEdge: "right",
      },
    });
    expect(chrome.vertical, entry.posture).toBe(true);
    expect(chrome.topBar, entry.posture).toBeNull();
    // Flush to the hardware edge, full height, as wide as the bar's inset.
    expect(chrome.sideBar, entry.posture).toEqual({ x: width - 64, y: 0, width: 64, height });
    // The bar floats over the picture: it reserves no column, so the picture
    // runs under it to the window edge and still keeps off the fold.
    const right = chrome.content.x + chrome.content.width;
    expect(right, `${entry.posture} picture edge`).toBeLessThanOrEqual(width);
    expect(chrome.content.x, `${entry.posture} leading`).toBeGreaterThanOrEqual(12);
    if (entry.fold !== null) {
      const clear = chrome.content.x >= entry.fold + 8 || right <= entry.fold;
      expect(clear, `${entry.posture} off the fold`).toBe(true);
    } else {
      expect(chrome.content.x, entry.posture).toBe(12);
      expect(right, entry.posture).toBe(width);
    }
    // The IME floats over the picture like the bar does: the picture keeps the
    // free height and only the key row docks above the IME.
    expect(chrome.content.y + chrome.content.height, entry.posture).toBeLessThanOrEqual(
      height - 20,
    );
    if (entry.ime > 0) {
      expect(chrome.keysStrip, entry.posture).not.toBeNull();
      expect(chrome.keysStrip!.y + chrome.keysStrip!.height, entry.posture).toBeLessThanOrEqual(
        height - entry.ime,
      );
    }
  }
});
