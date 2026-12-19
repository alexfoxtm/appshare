/**
 * The Neon rail styling contract (spec §3.1, §6.1–§6.2): exact sizes, spacing,
 * radii, colors, icon sizes and state treatments per surface, as snapshot-like
 * token assertions rather than behavior tests; structure and props stay identical.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const platform = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";

const native = vi.hoisted(() => ({
  OS: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as "ios" | "android",
}));

/**
 * The platform reduce-motion answer RoundButton reads: known off here, so a
 * press shrinks; a case flips it (or emits the change) for the tint-only path.
 */
const motion = vi.hoisted(() => {
  const listeners = new Map<string, (enabled: boolean) => void>();
  const state = { enabled: false };
  const announced: string[] = [];
  return {
    listeners,
    state,
    announced,
    accessibility: {
      isReduceMotionEnabled: async () => state.enabled,
      addEventListener(event: string, listener: (enabled: boolean) => void) {
        listeners.set(event, listener);
        return { remove: () => listeners.delete(event) };
      },
      announceForAccessibility: (text: string) => {
        announced.push(text);
      },
    },
  };
});

/**
 * The Animated press driver: RoundButton shrinks through timing, so the
 * calls pin the target and duration instead of a duration-less CSS class.
 */
const press = vi.hoisted(() => {
  /** Animated.timing configs per start, in order: press-in shrinks, release restores. */
  const configs: Array<{ toValue: number; duration: number }> = [];
  class Value {
    current: number;
    constructor(initial: number) {
      this.current = initial;
    }
    setValue = (value: number) => {
      this.current = value;
    };
    stopAnimation = () => {};
    /** The AnimatedValue surface processTransform checks before rejecting. */
    getValue = () => this.current;
  }
  return {
    configs,
    Value,
    timing: vi.fn((value: Value, config: { toValue: number; duration: number }) => {
      configs.push({ toValue: config.toValue, duration: config.duration });
      return { start: () => value.setValue(config.toValue) };
    }),
  };
});

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("react-native", () => {
  const a11y = (props: {
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityValue?: { text?: string };
    accessibilityHint?: string;
    accessibilityState?: {
      selected?: boolean;
      checked?: boolean;
      disabled?: boolean;
      expanded?: boolean;
    };
    disabled?: boolean;
  }) => ({
    role: props.accessibilityRole,
    "aria-label": props.accessibilityLabel,
    "aria-valuetext": props.accessibilityValue?.text,
    "aria-description": props.accessibilityHint,
    "aria-selected": props.accessibilityState?.selected,
    "aria-checked": props.accessibilityState?.checked,
    "aria-expanded": props.accessibilityState?.expanded,
    "aria-disabled": props.accessibilityState?.disabled ?? props.disabled,
  });
  /** RN resolves Animated styles in the animated wrapper, never in View. */
  const resolveAnimatedStyle = (style: unknown): unknown => {
    if (style instanceof press.Value) return style.current;
    if (Array.isArray(style)) return style.map(resolveAnimatedStyle);
    if (style !== null && typeof style === "object") {
      return Object.fromEntries(
        Object.entries(style).map(([key, value]) => [key, resolveAnimatedStyle(value)]),
      );
    }
    return style;
  };
  /** processTransform's invariant: a normal View rejects an Animated.Value. */
  const rejectAnimatedTransform = (style: unknown): void => {
    if (Array.isArray(style)) {
      style.forEach(rejectAnimatedTransform);
      return;
    }
    if (style === null || typeof style !== "object") return;
    const transform = (style as { transform?: unknown }).transform;
    if (!Array.isArray(transform)) return;
    for (const entry of transform) {
      for (const value of Object.values(entry ?? {})) {
        if (typeof (value as { getValue?: unknown } | null)?.getValue === "function") {
          throw new Error(
            "You passed an Animated.Value to a normal component. " +
              "You need to wrap that component in an Animated. For example, " +
              "replace <View /> by <Animated.View />.",
          );
        }
      }
    }
  };
  return {
    Platform: native,
    AppState: {
      currentState: "active",
      addEventListener: () => ({ remove: () => {} }),
    },
    View: ({
      children,
      style,
      className,
      testID,
      accessibilityElementsHidden,
      importantForAccessibility,
      accessibilityViewIsModal,
      onAccessibilityEscape,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      testID?: string;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityElementsHidden?: boolean;
      importantForAccessibility?: string;
      accessibilityViewIsModal?: boolean;
      onAccessibilityEscape?: () => void;
    }) => (
      <div
        data-testid={testID}
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        data-a11y-hidden={accessibilityElementsHidden ? "true" : undefined}
        data-important={importantForAccessibility}
        data-view-is-modal={accessibilityViewIsModal ? "true" : undefined}
        onKeyDown={(event) => {
          if (event.key === "Escape") onAccessibilityEscape?.();
        }}
        {...a11y(rest)}
      >
        {children}
      </div>
    ),
    ScrollView: ({
      children,
      className,
      contentContainerStyle,
    }: {
      children?: ReactNode;
      className?: string;
      contentContainerStyle?: { paddingLeft?: number; paddingRight?: number };
    }) => (
      <div
        data-scroll=""
        data-class={className}
        data-pad-left={contentContainerStyle?.paddingLeft}
        data-pad-right={contentContainerStyle?.paddingRight}
      >
        {children}
      </div>
    ),
    Pressable: ({
      children,
      style,
      className,
      disabled,
      onPress,
      onPressIn,
      onPressOut,
      animated,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      disabled?: boolean;
      onPress?: () => void;
      onPressIn?: () => void;
      onPressOut?: () => void;
      animated?: boolean;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean; checked?: boolean; disabled?: boolean };
    }) => {
      rejectAnimatedTransform(style);
      return (
        <button
          data-animated={animated ? "true" : undefined}
          data-class={className}
          data-style={JSON.stringify(style ?? null)}
          disabled={disabled}
          onClick={disabled ? undefined : onPress}
          onMouseDown={disabled ? undefined : onPressIn}
          onMouseUp={disabled ? undefined : onPressOut}
          {...a11y({ ...rest, disabled })}
        >
          {children}
        </button>
      );
    },
    Animated: {
      Value: press.Value,
      timing: press.timing,
      createAnimatedComponent: (Component: (props: Record<string, unknown>) => ReactNode) => {
        const AnimatedComponent = ({ style, ...props }: Record<string, unknown>) => (
          <Component {...props} animated style={resolveAnimatedStyle(style)} />
        );
        return AnimatedComponent;
      },
    },
    Easing: { out: (easing: unknown) => easing, quad: "quad" },
    AccessibilityInfo: motion.accessibility,
  };
});
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    size,
    tintColorClassName,
  }: {
    name: string | { ios: string; android: string };
    size?: number;
    tintColorClassName?: string;
  }) => (
    <span
      data-symbol={typeof name === "string" ? name : `${name.ios}|${name.android}`}
      data-size={size}
      data-tint={tintColorClassName}
    />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    numberOfLines,
    className,
  }: {
    children?: ReactNode;
    numberOfLines?: number;
    className?: string;
  }) => (
    <span data-number-of-lines={numberOfLines} data-class={className}>
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    className,
    testID,
  }: {
    children?: ReactNode;
    style?: unknown;
    className?: string;
    testID?: string;
  }) => (
    <div
      data-glass=""
      data-testid={testID}
      data-class={className}
      data-style={JSON.stringify(style ?? null)}
    >
      {children}
    </div>
  ),
}));

import { deriveMirrorChrome } from "./mirrorChrome.ts";
import { themeColorContrastRatio } from "../../lib/mobileTheme";
import {
  MirrorCornerButtons,
  MirrorHelpPopover,
  MirrorKeyStrip,
  MirrorMenuChoiceRow,
  MirrorMenuPanel,
  MirrorMenuRow,
  MirrorTopBar,
  helpPanelMinimums,
} from "./MirrorChromeSurface";
import {
  MIRROR_CHROME_BODY,
  MIRROR_CHROME_KEY_ROW,
  MIRROR_CHROME_MENU,
  MIRROR_CHROME_PANEL,
  MIRROR_CHROME_ROUND,
  MIRROR_CHROME_SELECTED_ROW,
  MIRROR_CHROME_TITLE,
} from "./mirrorChromeTokens";
import {
  MICROPHONE_ARM,
  MICROPHONE_IDLE,
  microphoneAnswered,
  microphoneSent,
  microphoneSession,
} from "./MicrophoneControl";

const isAndroid = platform === "android";
const iconSize = isAndroid ? 22 : 18;
const destructiveTint = isAndroid ? "accent-danger-foreground" : "accent-[#FF6961]";
const destructiveFill = isAndroid ? "bg-danger" : "bg-[#FF6961]/[0.16]";
const destructivePress = isAndroid ? "active:opacity-70" : "active:bg-[#FF6961]/[0.28]";
const activeFill = isAndroid ? "bg-primary" : "bg-[#0A84FF]";
const disabledTint = isAndroid ? "accent-foreground-muted" : "accent-[#8E8E93]";
const barInset = platform === "ios" ? "px-4" : "px-3";
const menuIconSize = isAndroid ? 20 : 16;

// Android follows the Material roles; iOS keeps the fixed dark platter pairs,
// which stay the same foregrounds in every appearance.
const titleText = isAndroid ? "text-foreground" : `text-[${MIRROR_CHROME_TITLE}]`;
const bodyText = isAndroid ? "text-foreground-muted" : `text-[${MIRROR_CHROME_BODY}]`;
const titleTint = isAndroid ? "accent-foreground" : `accent-[${MIRROR_CHROME_TITLE}]`;
const bodyTint = isAndroid ? "accent-foreground-muted" : `accent-[${MIRROR_CHROME_BODY}]`;
const roundSurface = isAndroid ? "bg-card" : `bg-[${MIRROR_CHROME_ROUND}]`;
const menuSurface = isAndroid ? "bg-card" : `bg-[${MIRROR_CHROME_MENU}]`;
const helpSurface = isAndroid ? "bg-card" : `bg-[${MIRROR_CHROME_PANEL}]`;
const keyRowSurface = isAndroid ? "bg-card" : `bg-[${MIRROR_CHROME_KEY_ROW}]`;
const chromeBorder = isAndroid ? "border-border" : "border-white/[0.08]";
const pillPress = isAndroid ? "active:bg-row-hover" : "active:bg-[#1F2024]";
const avatarSurface = isAndroid ? "bg-card-alt" : "bg-[#282A2E]";
const selectedRowSurface = isAndroid ? "bg-secondary" : `bg-[${MIRROR_CHROME_SELECTED_ROW}]`;
const selectedRowText = isAndroid ? "text-secondary-foreground" : titleText;
const selectedRowTint = isAndroid ? "accent-secondary-foreground" : titleTint;
const rowPress = isAndroid ? "active:bg-subtle-strong" : "active:bg-white/10";
const choiceFill = isAndroid ? "bg-secondary" : "bg-white/[0.16]";
const choiceLabel = isAndroid ? "text-secondary-foreground" : "text-white";
const choiceOffLabel = isAndroid ? "text-foreground" : bodyText;
const disabledWash = isAndroid ? "" : "opacity-[0.38]";

/** The text node under a class-bearing AppText mock, by its full copy. */
function textNode(container: ParentNode, text: string): Element {
  const found = [...container.querySelectorAll("span")].find(
    (span) => span.textContent === text && span.getAttribute("data-class") !== null,
  );
  if (!found) throw new Error(`Missing text "${text}"`);
  return found;
}

/** The product of every opacity utility on the element and its ancestors. */
function effectiveOpacity(element: Element): number {
  let opacity = 1;
  for (let node: Element | null = element; node; node = node.parentElement) {
    const classes = node.getAttribute("data-class") ?? "";
    for (const match of classes.matchAll(/opacity-\[(\d+(?:\.\d+)?)\]/g)) {
      opacity *= Number(match[1]);
    }
  }
  return opacity;
}

/** A foreground drawn over its surface at an opacity, measured like the eye sees it. */
function compositedContrast(foreground: string, surface: string, opacity: number): number {
  const channels = (hex: string) =>
    [1, 3, 5].map((index) => Number.parseInt(hex.slice(index, index + 2), 16));
  const [fg, bg] = [channels(foreground), channels(surface)];
  const blended = `#${fg
    .map((value, index) =>
      Math.round(value * opacity + (bg[index] ?? 0) * (1 - opacity))
        .toString(16)
        .padStart(2, "0"),
    )
    .join("")}`;
  return themeColorContrastRatio(blended, surface);
}

function setup() {
  native.OS = platform;
  motion.state.enabled = false;
  motion.listeners.clear();
  motion.announced.length = 0;
  press.configs.length = 0;
  press.timing.mockClear();
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(node: ReactNode) {
      await act(async () => root.render(node));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
    styleOf(element: Element | null | undefined) {
      if (!element) throw new Error("Expected an element with captured style");
      return JSON.parse(element.getAttribute("data-style") ?? "null") as Record<string, number>;
    },
    cls(element: Element | null | undefined) {
      if (!element) throw new Error("Expected an element with captured classes");
      return element.getAttribute("data-class") ?? "";
    },
    button(label: string) {
      const found = container.querySelector(`button[aria-label="${label}"]`);
      if (!found) throw new Error(`Missing button "${label}"`);
      return found;
    },
    container,
  };
}

const actions = {
  displayName: "Studio Display (2)",
  displayDisabled: false,
  onOpenDisplay: () => {},
  onDisconnect: () => {},
  onHelp: () => {},
  onOverflow: () => {},
  helpVisible: true,
};

test("the top bar pins one line of tonal round targets with the exact chrome tokens", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const bar = screen.container.querySelector('[data-testid="mirror-chrome"]')!;
    expect(screen.styleOf(bar)).toMatchObject({ left: 0, top: 28, width: 390, height: 56 });
    // One line: 4 dp chrome gap, 12 dp Android / 16 pt iOS edge inset.
    expect(screen.cls(bar)).toContain("flex-row");
    expect(screen.cls(bar)).toContain("gap-1");
    expect(screen.cls(bar)).toContain(barInset);

    // X: secondary-destructive tonal rose, never a solid red slab.
    const exit = screen.button("Disconnect");
    expect(screen.cls(exit)).toContain("rounded-full");
    expect(screen.cls(exit)).toContain(roundSurface);
    expect(screen.cls(exit)).toContain("size-11");
    expect(screen.cls(exit)).toContain("android:size-12");
    expect(screen.cls(exit)).toContain(destructiveFill);
    expect(screen.cls(exit)).toContain(destructivePress);
    // Android's destructive surface is the Material error container (tonal,
    // never solid red); iOS keeps the rose overlay instead.
    if (isAndroid) expect(screen.cls(exit)).toContain("bg-danger");
    else expect(screen.cls(exit)).not.toContain("bg-danger");
    expect(screen.cls(exit)).not.toContain("bg-secondary");
    const exitIcon = exit.querySelector("[data-symbol]")!;
    expect(exitIcon.getAttribute("data-size")).toBe(String(iconSize));
    expect(exitIcon.getAttribute("data-tint")).toBe(destructiveTint);

    const title = screen.button("Open display options");
    if (platform === "android") {
      expect(screen.cls(title)).toContain("android:size-12");
      expect(screen.cls(title)).toContain("rounded-full");
      expect(screen.cls(title)).toContain(roundSurface);
      expect(title.textContent).toBe("");
      expect(title.getAttribute("aria-valuetext")).toBe(actions.displayName);
      const icon = title.querySelector('[data-symbol="desktopcomputer"]')!;
      expect(icon.getAttribute("data-size")).toBe(String(iconSize));
      expect(icon.getAttribute("data-tint")).toBe(bodyTint);
    } else {
      expect(screen.cls(title)).toContain(pillPress);
      expect(screen.cls(title)).not.toMatch(/(^| )bg-secondary( |$)/);
      expect(title.textContent).toContain("Studio Display (2)");
      const avatar = title.querySelector("[data-class]")!;
      expect(screen.cls(avatar)).toContain("size-7");
      expect(screen.cls(avatar)).toContain(avatarSurface);
      // The chip is a fixed dark surface: its avatar glyph, name and chevron use
      // the fixed pairs, never the light theme's near-black foreground.
      expect(avatar.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(bodyTint);
      expect(textNode(title, "Studio Display (2)").getAttribute("data-class")).toContain(titleText);
      expect(title.querySelector('[data-symbol="chevron.down"]')!.getAttribute("data-tint")).toBe(
        bodyTint,
      );
    }

    // Rest overflow: the same tonal circle and the fixed body glyph.
    const overflow = screen.button("More options");
    expect(screen.cls(overflow)).toContain("rounded-full");
    expect(screen.cls(overflow)).toContain(roundSurface);
    const overflowIcon = overflow.querySelector("[data-symbol]")!;
    expect(overflowIcon.getAttribute("data-size")).toBe(String(iconSize));
    expect(overflowIcon.getAttribute("data-tint")).toBe(bodyTint);

    // The keyboard control beside it is a fixed dark target too, checked or not.
    expect(
      screen.button("Show keyboard").querySelector("[data-symbol]")!.getAttribute("data-tint"),
    ).toBe(bodyTint);

    // Every enabled button morphs and tints on press; the 0.96 shrink is an
    // Animated 120 ms ease-out now (a class-based active: carries no
    // duration), so no scale class stays on the button itself.
    for (const label of ["Disconnect", "More options"]) {
      const pressed = screen.cls(screen.button(label));
      expect(pressed).toContain("active:rounded-2xl");
      expect(pressed).toContain("active:opacity-70");
      expect(pressed).not.toContain("scale-");
    }
  } finally {
    await screen.dispose();
  }
});

test("a narrow bar drops the display name first and keeps icon, chevron and spoken name", async () => {
  // With Disconnect, Keyboard, Help and More drawn, 375 pt leaves the name 79
  // and 350 pt leaves it 54; one folded item returns 48.
  const screen = setup();
  try {
    for (const [width, drawn] of [
      [350, false],
      [375, true],
    ] as const) {
      await screen.mount(
        <MirrorTopBar
          {...actions}
          rect={{ x: 0, y: 28, width, height: 56 }}
          keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
        />,
      );
      const title = screen.button("Open display options");
      // The full name is always spoken, even when the pill cannot draw it.
      expect(title.getAttribute("aria-valuetext")).toBe(actions.displayName);
      expect(title.querySelector('[data-symbol="desktopcomputer"]')).not.toBeNull();
      // Every target keeps its platform size; only the name gives way.
      expect(screen.cls(title)).toContain("min-h-[44px]");
      expect(screen.cls(screen.button("More options"))).toContain("size-11");
      if (platform === "ios") {
        expect(title.querySelector('[data-symbol="chevron.down"]')).not.toBeNull();
        expect(title.textContent).toBe(drawn ? actions.displayName : "");
      } else {
        // Android never draws the name in the bar: the round pill carries it.
        expect(title.textContent).toBe("");
      }
    }

    // A folded Keyboard is room the name gets back, same 350 pt bar.
    if (platform === "ios") {
      await screen.mount(
        <MirrorTopBar
          {...actions}
          rect={{ x: 0, y: 28, width: 350, height: 56 }}
          keyboard={null}
        />,
      );
      expect(screen.button("Open display options").textContent).toBe(actions.displayName);
    }
  } finally {
    await screen.dispose();
  }
});

test("a round chrome press shrinks to 0.96 over 120 ms, and holds still under Reduce Motion", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    // The platform answered reduce-motion off, so a press animates.
    await act(async () => {});
    const overflow = screen.button("More options") as HTMLElement;
    expect(press.timing).not.toHaveBeenCalled();

    act(() => overflow.dispatchEvent(new MouseEvent("mousedown", { bubbles: true })));
    expect(press.timing).toHaveBeenLastCalledWith(
      expect.anything(),
      expect.objectContaining({ toValue: 0.96, duration: 120, useNativeDriver: true }),
    );
    act(() => overflow.dispatchEvent(new MouseEvent("mouseup", { bubbles: true })));
    expect(press.timing).toHaveBeenLastCalledWith(
      expect.anything(),
      expect.objectContaining({ toValue: 1, duration: 120, useNativeDriver: true }),
    );
    expect(press.configs).toEqual([
      { toValue: 0.96, duration: 120 },
      { toValue: 1, duration: 120 },
    ]);

    // Reduce Motion on: the press only deepens the tint, never moves the button.
    press.timing.mockClear();
    press.configs.length = 0;
    act(() => motion.listeners.get("reduceMotionChanged")?.(true));
    act(() => overflow.dispatchEvent(new MouseEvent("mousedown", { bubbles: true })));
    act(() => overflow.dispatchEvent(new MouseEvent("mouseup", { bubbles: true })));
    expect(press.timing).not.toHaveBeenCalled();
    expect(screen.cls(overflow)).toContain("active:opacity-70");
    expect(screen.cls(overflow)).not.toContain("scale-");
  } finally {
    await screen.dispose();
  }
});

test("a round chrome press rides an Animated pressable, never a plain one", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    // RN 0.88.1: a plain Pressable hands its style to View, and processTransform
    // rejects the scale's Animated.Value. The animated wrapper resolves it
    // before the host sees it.
    const overflow = screen.button("More options");
    expect(overflow.getAttribute("data-animated")).toBe("true");
    expect(overflow.getAttribute("data-style")).toBe(JSON.stringify({ transform: [{ scale: 1 }] }));
  } finally {
    await screen.dispose();
  }
});

test("an active keyboard toggle morphs to the platform squircle fill", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: true, disabled: false, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Hide keyboard");
    expect(keyboard.getAttribute("aria-selected")).toBe("true");
    expect(screen.cls(keyboard)).toContain("rounded-2xl");
    expect(screen.cls(keyboard)).toContain(activeFill);
    expect(keyboard.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
      "accent-primary-foreground",
    );
  } finally {
    await screen.dispose();
  }
});

test("the input-mode button flips Direct Touch and Trackpad with one press, same on both platforms", async () => {
  const screen = setup();
  const onSelect = vi.fn();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={null}
        inputMode={{ mode: "directTouch", disabled: false, onSelect }}
      />,
    );
    const toTrackpad = screen.button("Switch to Trackpad");
    expect(screen.cls(toTrackpad)).not.toContain(activeFill);
    await act(async () => (toTrackpad as HTMLElement).click());
    expect(onSelect).toHaveBeenCalledWith("touchpad");

    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={null}
        inputMode={{ mode: "touchpad", disabled: false, onSelect }}
      />,
    );
    const toDirect = screen.button("Switch to Direct Touch");
    expect(screen.cls(toDirect)).toContain(`rounded-2xl ${activeFill}`);
    await act(async () => (toDirect as HTMLElement).click());
    expect(onSelect).toHaveBeenLastCalledWith("directTouch");
  } finally {
    await screen.dispose();
  }
});

test("a disabled chrome button washes out with no press feedback", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Show keyboard");
    expect(keyboard.getAttribute("aria-disabled")).toBe("true");
    // iOS washes the whole target; Android disables by the muted role alone,
    // because no pair reaches 3:1 under the 0.38 wash.
    if (disabledWash === "") expect(screen.cls(keyboard)).not.toContain("opacity-[0.38]");
    else expect(screen.cls(keyboard)).toContain(disabledWash);
    expect(screen.cls(keyboard)).not.toContain("active:");
    expect(keyboard.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(disabledTint);
  } finally {
    await screen.dispose();
  }
});

test("the horizontal top bar holds the full item set: a missing grant disables, never removes", async () => {
  // The Galaxy's rail is this one row (rail spec §2.1, §4.1): every control
  // stays drawn in order, and only its disabled state follows the grant.
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 24, width: 712, height: 56 }}
        keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
        inputMode={{ mode: "directTouch", disabled: true, onSelect: () => {} }}
      />,
    );
    const labels = [...screen.container.querySelectorAll("button")].map((button) =>
      button.getAttribute("aria-label"),
    );
    expect(labels).toEqual([
      "Disconnect",
      "Open display options",
      "Switch to Trackpad",
      "Show keyboard",
      "Gestures and help",
      "More options",
    ]);
    for (const label of ["Switch to Trackpad", "Show keyboard"]) {
      expect(screen.button(label).getAttribute("aria-disabled")).toBe("true");
    }
    // The rest of the set stays live beside the disabled pair.
    for (const label of [
      "Disconnect",
      "Open display options",
      "Gestures and help",
      "More options",
    ]) {
      expect(screen.button(label).getAttribute("aria-disabled")).toBe("false");
    }

    if (platform === "android") {
      const chrome = deriveMirrorChrome({
        platform,
        window: { width: 200, height: 200 },
        safeArea: { left: 0, right: 0, top: 0, bottom: 0 },
        hinge: null,
        keyboardReservedHeight: 100,
      });
      expect(chrome.topBarHelp).toBe(false);
      expect(chrome.topBarInput).toBe(false);
      expect(chrome.keyboardInTopBar).toBe(true);
      await screen.mount(
        <MirrorTopBar
          {...actions}
          rect={chrome.topBar!}
          helpVisible={chrome.topBarHelp}
          keyboard={{ checked: true, disabled: false, onToggle: () => {} }}
        />,
      );
      const scroller = screen.container.querySelector("[data-scroll]")!;
      for (const label of ["Disconnect", "Open display options", "Hide keyboard", "More options"]) {
        expect(scroller.contains(screen.button(label))).toBe(true);
      }
    }
  } finally {
    await screen.dispose();
  }
});

test("corner buttons draw keyboard only until a clipboard capability exists", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorCornerButtons
        keyboardRect={{ x: 334, y: 740, width: 48, height: 48 }}
        clipboardRect={null}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Show keyboard");
    expect(screen.styleOf(keyboard.parentElement!)).toMatchObject({ left: 334, top: 740 });
    expect(screen.cls(keyboard)).toContain(roundSurface);
    expect(screen.container.querySelector('button[aria-label="Send clipboard"]')).toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("the overflow panel is the dark M3 surface with a 48 back header", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel
        rect={{ x: 98, y: 92, width: 280, height: 300 }}
        title="Scaling"
        onBack={() => {}}
        onClose={() => {}}
      >
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
      </MirrorMenuPanel>,
    );
    const panel = screen.container.querySelector('[role="menu"]')!;
    expect(screen.cls(panel)).toContain("rounded-2xl");
    expect(screen.cls(panel)).toContain(menuSurface);
    expect(screen.cls(panel)).toContain(chromeBorder);
    expect(screen.styleOf(panel).elevation).toBe(6);
    const back = screen.button("Back");
    expect(screen.cls(back)).toContain("min-h-[48px]");
    // The menu is a fixed dark platter in both appearances: the header's
    // title, Back chevron and Close x are fixed pairs, not theme roles.
    expect(back.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(bodyTint);
    expect(textNode(panel, "Scaling").getAttribute("data-class")).toContain(titleText);
    expect(screen.button("Done").textContent).toBe("Done");
  } finally {
    await screen.dispose();
  }
});

test("the menu panel is a named modal with a labeled Done and an escape route", async () => {
  const screen = setup();
  const onClose = vi.fn();
  const onEscape = vi.fn();
  try {
    await screen.mount(
      <MirrorMenuPanel
        rect={{ x: 98, y: 92, width: 280, height: 300 }}
        onClose={onClose}
        onEscape={onEscape}
      >
        <MirrorMenuRow icon="keyboard" title="Keys" onPress={() => {}} />
      </MirrorMenuPanel>,
    );
    const panel = screen.container.querySelector('[role="menu"]')!;
    expect(panel.getAttribute("aria-label")).toBe("More options");
    // VoiceOver is held inside the panel, so it must own both ways out.
    expect(panel.getAttribute("data-view-is-modal")).toBe("true");
    await act(async () => {
      panel.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    });
    expect(onEscape).toHaveBeenCalledOnce();
    // The root has no Back; the labeled Done is the visible way out.
    expect(screen.container.querySelector('button[aria-label="Back"]')).toBeNull();
    await act(async () => (screen.button("Done") as HTMLElement).click());
    expect(onClose).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});

test("overflow rows paint rest, selected and disabled per the state matrix", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuRow
          icon="desktopcomputer"
          title="Display"
          value="Studio"
          chevron
          onPress={() => {}}
        />
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
        <MirrorMenuRow icon="keyboard" title="Locked" disabled onPress={() => {}} />
        <MirrorMenuRow icon="minus" title="Remove" destructive onPress={() => {}} />
      </MirrorMenuPanel>,
    );
    const rest = screen.button("Display");
    expect(screen.cls(rest)).toContain("min-h-[48px]");
    expect(screen.cls(rest)).not.toContain(selectedRowSurface);
    expect(rest.querySelector("[data-symbol]")!.getAttribute("data-size")).toBe(
      String(menuIconSize),
    );
    // The fixed platter owns every rest role: icon and chevron body, the
    // title bright and the trailing value muted but still fixed.
    expect(rest.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(bodyTint);
    expect(textNode(rest, "Display").getAttribute("data-class")).toContain(titleText);
    expect(textNode(rest, "Studio").getAttribute("data-class")).toContain(bodyText);
    expect(rest.querySelector('[data-symbol="chevron.right"]')!.getAttribute("data-tint")).toBe(
      bodyTint,
    );

    // Selected: tonal row fill plus the fixed bright checkmark, never a red slab.
    const selected = screen.button("Keys");
    expect(selected.getAttribute("aria-checked")).toBe("true");
    expect(screen.cls(selected)).toContain(selectedRowSurface);
    expect(screen.cls(selected)).toContain("rounded-xl");
    const checks = [...selected.querySelectorAll("[data-symbol]")].map((icon) =>
      icon.getAttribute("data-tint"),
    );
    expect(checks).toContain(selectedRowTint);
    expect(textNode(selected, "Keys").getAttribute("data-class")).toContain(selectedRowText);

    // Disabled: no press feedback, and the iOS wash or Android's muted role.
    const locked = screen.button("Locked");
    expect(locked.getAttribute("aria-disabled")).toBe("true");
    if (disabledWash === "") {
      expect(screen.cls(locked)).not.toContain("opacity-[0.38]");
      expect(textNode(locked, "Locked").getAttribute("data-class")).toContain(
        "text-foreground-muted",
      );
    } else {
      expect(screen.cls(locked)).toContain(disabledWash);
    }
    expect(screen.cls(locked)).not.toContain("active:");

    // Destructive keeps its rose meaning on the fixed platter; it never
    // collapses into the body tone or the light theme's unreadable red.
    const destructive = screen.button("Remove");
    expect(destructive.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
      destructiveTint,
    );

    // On iOS no enabled control on the fixed platter may fall back to a theme
    // foreground role: those are the light theme's near-black values.
    if (!isAndroid) {
      for (const symbol of screen.container.querySelectorAll("[data-symbol]")) {
        expect(symbol.getAttribute("data-tint")).not.toMatch(
          /accent-(foreground|secondary-foreground|primary-text)/,
        );
      }
      for (const span of screen.container.querySelectorAll("span[data-class]")) {
        expect(span.getAttribute("data-class")).not.toMatch(
          /text-(foreground|secondary-foreground)/,
        );
      }
    }
  } finally {
    await screen.dispose();
  }
});

test("the key strip is one dark row of 36-high keys with the hide pinned", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled={false}
        onPress={() => {}}
        onHide={() => {}}
        hideLabel="Hide keyboard"
        hideIcon="keyboard"
      />,
    );
    const strip = screen.container.querySelector('[aria-label="Key row"]')!;
    expect(screen.styleOf(strip)).toMatchObject({ top: 748, height: 48 });
    expect(screen.cls(strip)).toContain(keyRowSurface);
    expect(screen.cls(strip)).toContain(chromeBorder);
    const keys = [...strip.querySelectorAll('button[aria-label$="key"]')];
    expect(keys.length).toBeGreaterThanOrEqual(7);
    for (const key of keys) {
      expect(screen.cls(key)).toContain("rounded-full");
      expect(screen.cls(key)).toContain("bg-secondary");
      expect(screen.cls(key)).toContain("min-w-[44px]");
    }
    // The hide action rides the same row, on the same tonal circle, with the
    // fixed body glyph of every round chrome target.
    const hide = screen.button("Hide keyboard");
    expect(strip.contains(hide)).toBe(true);
    expect(screen.cls(hide)).toContain(roundSurface);
    expect(hide.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(bodyTint);
    // The command keys keep their themed fill and themed label pair.
    for (const key of keys) {
      expect(key.querySelector("span")!.getAttribute("data-class")).toContain(
        "text-secondary-foreground",
      );
    }
  } finally {
    await screen.dispose();
  }
});

test("a disabled strip refuses every key without hiding the row", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled
        onPress={() => {}}
        onHide={() => {}}
        hideLabel="Hide keyboard"
        hideIcon="keyboard"
      />,
    );
    const keys = [...screen.container.querySelectorAll('button[aria-label$="key"]')];
    expect(keys.length).toBeGreaterThanOrEqual(7);
    for (const key of keys) {
      expect((key as HTMLButtonElement).disabled).toBe(true);
      expect(screen.cls(key)).toContain("opacity-60");
    }
  } finally {
    await screen.dispose();
  }
});

test("the help popover is the compact anchored platter with five gesture rows", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorHelpPopover
        anchor={{ x: 300, y: 28, width: 48, height: 48 }}
        mode="directTouch"
        window={{ width: 390, height: 844 }}
        safeArea={{ top: 0, bottom: 0, left: 0, right: 0 }}
        onClose={() => {}}
      />,
    );
    const popover = screen.container.querySelector('[data-testid="mirror-help"]')!;
    const width = (screen.styleOf(popover).width ?? 0) as number;
    expect(width).toBeLessThanOrEqual(272);
    expect(screen.cls(popover)).toContain("rounded-2xl");
    expect(screen.cls(popover)).toContain(helpSurface);
    expect(screen.container.textContent).toContain("Direct Touch gestures");
    // Fit is the supported reset the zoom switch offers; no double-tap
    // recognizer exists on the picture, so the sheet never promises one.
    expect(screen.container.textContent).toContain("Pinch = local zoom (Fit resets)");
    expect(screen.container.textContent).not.toContain("double-tap");
    // The panel is a fixed dark platter in every theme: its title and rows use
    // the fixed chrome pairs, never the theme's foreground roles.
    const spans = [...popover.querySelectorAll("span")];
    const title = spans.find((span) => span.textContent === "Direct Touch gestures")!;
    expect(title.getAttribute("data-class")).toContain(titleText);
    const row = spans.find((span) => span.textContent === "Pinch = local zoom (Fit resets)")!;
    expect(row.getAttribute("data-class")).toContain(bodyText);
    if (!isAndroid) {
      for (const span of spans.filter(
        (candidate) => candidate.getAttribute("data-class") !== null,
      )) {
        expect(span.getAttribute("data-class")).not.toContain("text-foreground");
      }
    }
  } finally {
    await screen.dispose();
  }
});

test("a cramped help sheet keeps its floor and asks the IME to drop", async () => {
  const screen = setup();
  const dismiss = vi.fn();
  try {
    await screen.mount(
      <MirrorHelpPopover
        anchor={{ x: 300, y: 120, width: 48, height: 48 }}
        mode="touchpad"
        window={{ width: 320, height: 200 }}
        safeArea={{ top: 0, bottom: 0, left: 0, right: 0 }}
        bottomBound={60}
        imeVisible
        onDismissIme={dismiss}
        fontScale={3.12}
        onClose={() => {}}
      />,
    );
    const popover = screen.container.querySelector('[data-testid="mirror-help"]')!;
    const style = screen.styleOf(popover);
    // The header and one row at max type, never the zero the IME left.
    expect(style.maxHeight).toBeGreaterThanOrEqual(helpPanelMinimums(3.12).readable);
    // And the guaranteed panel still sits inside the window.
    expect((style.top ?? 0) + (style.maxHeight ?? 0)).toBeLessThanOrEqual(200);
    // One ask per cramped opening, so the IME drops and the layout recomputes.
    expect(dismiss).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});

test("the display item reads the current display as its value; an open surface reports expanded", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={null}
        helpOpen
      />,
    );
    expect(screen.button("Open display options").getAttribute("aria-valuetext")).toBe(
      "Studio Display (2)",
    );
    expect(screen.button("Open display options").getAttribute("aria-expanded")).toBe("false");
    expect(screen.button("Gestures and help").getAttribute("aria-expanded")).toBe("true");
    expect(screen.button("More options").getAttribute("aria-expanded")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

test("menu rows read title and value, hint at submenus, and keep text uncapped", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuRow
          icon="desktopcomputer"
          title="Display"
          value="Studio"
          chevron
          onPress={() => {}}
        />
        <MirrorMenuRow
          icon="slider.horizontal.3"
          title="Quality"
          value="Auto"
          submenu
          chevron
          onPress={() => {}}
        />
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
        <MirrorMenuChoiceRow
          icon="timer"
          title="Frame rate"
          choices={[
            { value: "auto", label: "Auto" },
            { value: "60", label: "60 fps" },
          ]}
          selected="auto"
          note="Screen shares only."
          onSelect={() => {}}
        />
      </MirrorMenuPanel>,
    );
    // The panel owns the reading order under a name.
    expect(screen.container.querySelector('[role="menu"]')!.getAttribute("aria-label")).toBe(
      "More options",
    );
    const display = screen.button("Display");
    expect(display.getAttribute("role")).toBe("menuitem");
    expect(display.getAttribute("aria-valuetext")).toBe("Studio");
    // Display closes the menu and opens its own surface: not a submenu.
    expect(display.getAttribute("aria-description")).toBeNull();
    // A row that swaps the panel for a submenu page says so.
    expect(screen.button("Quality").getAttribute("aria-description")).toBe("Opens submenu");
    expect(screen.button("Keys").getAttribute("aria-checked")).toBe("true");
    // Dynamic Type: no text is capped to one line; rows wrap and grow instead.
    for (const text of screen.container.querySelectorAll("span")) {
      expect(text.getAttribute("data-number-of-lines")).toBeNull();
    }
    // The choice row's leading icon repeats the title: decorative, hidden.
    const group = screen.container.querySelector('[role="radiogroup"]')!;
    const icon = screen.container.querySelector('[data-symbol="timer"]')!;
    expect(icon.parentElement!.getAttribute("data-a11y-hidden")).toBe("true");
    expect(icon.parentElement!.getAttribute("data-important")).toBe("no-hide-descendants");
    // The selected segment is a light overlay on the fixed platter, so its
    // white 13 pt label stays readable; the rest use the fixed body pair.
    const segments = [...group.querySelectorAll('button[role="radio"]')];
    const picked = segments.find((segment) => segment.getAttribute("aria-checked") === "true")!;
    const unpicked = segments.find((segment) => segment.getAttribute("aria-checked") === "false")!;
    expect(screen.cls(picked)).toContain(choiceFill);
    expect(textNode(picked, "Auto").getAttribute("data-class")).toContain(choiceLabel);
    expect(textNode(unpicked, "60 fps").getAttribute("data-class")).toContain(choiceOffLabel);
    expect(textNode(screen.container, "Frame rate").getAttribute("data-class")).toContain(
      titleText,
    );
    expect(textNode(screen.container, "Screen shares only.").getAttribute("data-class")).toContain(
      bodyText,
    );
  } finally {
    await screen.dispose();
  }
});

test("a disabled choice dims the control but keeps its reason readable", async () => {
  const screen = setup();
  const onSelect = vi.fn();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuChoiceRow
          icon="timer"
          title="Frame rate"
          choices={[
            { value: "auto", label: "Auto" },
            { value: "60", label: "60 fps" },
          ]}
          selected="auto"
          disabled
          note="Screen shares only."
          onSelect={onSelect}
        />
      </MirrorMenuPanel>,
    );
    const group = screen.container.querySelector('[role="radiogroup"]')!;
    const note = textNode(screen.container, "Screen shares only.");
    // The note is the reason the control cannot act, so the disabled wash must
    // not cover it: the body pair stays 9.45:1 on the menu, while washed it fell
    // to 2.51:1.
    const noteOpacity = effectiveOpacity(note);
    // On iOS the pair is the fixed platter's; Android's pair is held by
    // mirrorHelpContrast.test.ts against the resolved Material roles.
    if (!isAndroid) {
      expect(
        compositedContrast(MIRROR_CHROME_BODY, MIRROR_CHROME_MENU, noteOpacity),
      ).toBeGreaterThanOrEqual(4.5);
    }
    expect(noteOpacity).toBe(1);
    // The control itself still reads as disabled: the iOS wash or Android's
    // muted role, and no action.
    if (isAndroid) {
      expect(effectiveOpacity(textNode(screen.container, "Frame rate"))).toBe(1);
      expect(textNode(screen.container, "Frame rate").getAttribute("data-class")).toContain(
        "text-foreground-muted",
      );
    } else {
      expect(effectiveOpacity(textNode(screen.container, "Frame rate"))).toBeCloseTo(0.38);
    }
    // An unavailable control never paints its selected segment as active.
    if (isAndroid) {
      const picked = [...group.querySelectorAll('button[role="radio"]')].find(
        (segment) => segment.getAttribute("aria-checked") === "true",
      )!;
      expect(screen.cls(picked)).not.toContain("bg-secondary");
      expect(textNode(picked, "Auto").getAttribute("data-class")).toContain(
        "text-foreground-muted",
      );
    }
    for (const segment of group.querySelectorAll('button[role="radio"]')) {
      expect((segment as HTMLButtonElement).disabled).toBe(true);
      expect(segment.getAttribute("aria-disabled")).toBe("true");
      (segment as HTMLButtonElement).click();
    }
    expect(onSelect).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("a single disabled choice keeps its own dimmed label while the row stays active", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuChoiceRow
          icon="arrow.up.left.and.arrow.down.right"
          title="Scaling"
          choices={[
            { value: "fit", label: "Fit screen" },
            { value: "fill", label: "Fill screen", disabled: true },
          ]}
          selected="fit"
          onSelect={() => {}}
        />
      </MirrorMenuPanel>,
    );
    const group = screen.container.querySelector('[role="radiogroup"]')!;
    const segment = (label: string) =>
      [...group.querySelectorAll('button[role="radio"]')].find(
        (candidate) => candidate.getAttribute("aria-label") === label,
      )!;
    // Only the unavailable segment is dimmed; the row itself is not.
    if (isAndroid) {
      expect(screen.cls(segment("Fill screen"))).not.toContain("opacity-[0.38]");
      expect(effectiveOpacity(segment("Fill screen"))).toBe(1);
    } else {
      expect(screen.cls(segment("Fill screen"))).toContain("opacity-[0.38]");
      expect(effectiveOpacity(segment("Fill screen"))).toBeCloseTo(0.38);
    }
    expect(screen.cls(segment("Fit screen"))).not.toContain("opacity-[0.38]");
    if (isAndroid) {
      // A disabled segment is visibly dimmer than an enabled unselected one.
      expect(textNode(segment("Fill screen"), "Fill screen").getAttribute("data-class")).toContain(
        "text-foreground-muted",
      );
      expect(textNode(segment("Fit screen"), "Fit screen").getAttribute("data-class")).toContain(
        "text-secondary-foreground",
      );
    }
  } finally {
    await screen.dispose();
  }
});

test("a short window keeps every root row reachable in a bounded scroll with Back pinned", async () => {
  // A 360 pt window with zero insets leaves a 280 pt panel bound while six
  // 48 pt root rows already need 288 before padding: the rows must scroll
  // under a pinned Back header instead of clipping.
  const screen = setup();
  const rows = ["Display", "Quality", "Keys", "Clipboard", "Gestures & help", "Reset view"];
  try {
    await screen.mount(
      <MirrorMenuPanel
        rect={{ x: 8, y: 72, width: 280, height: 280 }}
        title="Options"
        onBack={() => {}}
      >
        {rows.map((title) => (
          <MirrorMenuRow key={title} icon="keyboard" title={title} onPress={() => {}} />
        ))}
      </MirrorMenuPanel>,
    );
    const panel = screen.container.querySelector('[role="menu"]')!;
    // The panel is bounded instead of growing with its rows.
    expect(screen.styleOf(panel).maxHeight).toBe(280);
    expect(screen.cls(panel)).toContain("overflow-hidden");
    const scroller = panel.querySelector("[data-scroll]");
    expect(scroller).not.toBeNull();
    // The Back header stays pinned outside the scroller.
    const back = screen.button("Back");
    expect(panel.contains(back)).toBe(true);
    expect(scroller!.contains(back)).toBe(false);
    expect(screen.cls(back)).toContain("min-h-[48px]");
    // Every root row rides the scroller, so all six stay reachable.
    for (const title of rows) {
      const row = screen.button(title);
      expect(scroller!.contains(row)).toBe(true);
    }
  } finally {
    await screen.dispose();
  }
});

test("the session microphone keeps one icon at any phone width and announces each fallback notice once", async () => {
  const screen = setup();
  const onPress = vi.fn();
  try {
    let state = microphoneAnswered(
      microphoneSent(microphoneSession(MICROPHONE_IDLE, true), MICROPHONE_ARM),
      "microphone.armed",
    );
    const mountAt = (width: number) =>
      screen.mount(
        <MirrorTopBar
          {...actions}
          rect={{ x: 0, y: 28, width, height: 56 }}
          keyboard={null}
          microphone={{ state, onPress }}
        />,
      );
    // The same control, not a device variant: one icon, no text, at 320 and 1024.
    await mountAt(320);
    const narrow = screen.button("Microphone on");
    expect(narrow.textContent).toBe("");
    expect(narrow.querySelectorAll("[data-symbol]").length).toBe(1);
    const narrowHtml = narrow.outerHTML;
    await mountAt(1024);
    expect(screen.button("Microphone on").outerHTML).toBe(narrowHtml);
    expect(motion.announced).toEqual([]);

    // Each Mac fallback is announced once, and a held notice is not repeated.
    const notices = [
      ["needsTrust", "Allow microphone access on the Mac"],
      ["denied", "Microphone access was denied"],
      ["stopped", "Phone microphone stopped"],
      ["replaced", "Another phone took the microphone"],
    ] as const;
    for (const [notice, copy] of notices) {
      state = Object.assign({}, state, { phase: "off" as const, notice });
      await mountAt(390);
      expect(motion.announced.at(-1)).toBe(copy);
      const count = motion.announced.length;
      await mountAt(390);
      expect(motion.announced.length).toBe(count);
    }

    // The press is the stage's command, never a state the button invents.
    await act(async () => (screen.button("Microphone") as HTMLElement).click());
    expect(onPress).toHaveBeenCalledOnce();
  } finally {
    await screen.dispose();
  }
});
