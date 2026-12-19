// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * The keyboard accessory strip's contract (Neon spec §5): seven named keys in reading order on
 * one scrolling row, never a second row or an orphaned return, hide pinned far-right outside
 * the content, each key named and sending its exact HID usage on the existing path (disabled
 * without a grant). The chrome draws it only above the open IME or from the overflow toggle.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));

/** The live ScrollView props, so a case can drive its layout, content and offset. */
const scrollHandlers = vi.hoisted(() => ({
  props: {} as {
    onLayout?: (event: { nativeEvent: { layout: { width: number; height: number } } }) => void;
    onContentSizeChange?: (width: number, height: number) => void;
    onScroll?: (event: { nativeEvent: { contentOffset: { x: number; y: number } } }) => void;
    contentContainerStyle?: { paddingLeft?: number; paddingRight?: number };
    style?: { flexGrow?: number; flexShrink?: number };
  },
}));

/** The key strip's hide button shrinks through Animated.timing; these cases never press it. */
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
  AccessibilityInfo: {
    isReduceMotionEnabled: async () => false,
    addEventListener: () => ({ remove: () => {} }),
  },
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    className,
    style,
    testID,
  }: ComponentProps<typeof import("react-native").View> & { className?: string }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-class={className}
      data-testid={testID}
      style={style as React.CSSProperties | undefined}
    >
      {children}
    </div>
  ),
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    className,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { disabled?: boolean };
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      data-target={className}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
  ScrollView: (props: {
    children?: ReactNode;
    horizontal?: boolean;
    contentContainerStyle?: { paddingLeft?: number; paddingRight?: number };
    style?: { flexGrow?: number; flexShrink?: number };
    onLayout?: (event: { nativeEvent: { layout: { width: number; height: number } } }) => void;
    onContentSizeChange?: (width: number, height: number) => void;
    onScroll?: (event: { nativeEvent: { contentOffset: { x: number; y: number } } }) => void;
    keyboardShouldPersistTaps?: string;
  }) => {
    scrollHandlers.props = props;
    return (
      <div
        data-scroll="true"
        data-horizontal={props.horizontal === true ? "true" : "false"}
        data-persist-taps={props.keyboardShouldPersistTaps}
      >
        {props.children}
      </div>
    );
  },
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    className,
    fallbackClassName,
    style,
    glassEffectStyle,
    tintColor,
  }: {
    children: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    className?: string;
    fallbackClassName?: string;
    style?: React.CSSProperties;
    glassEffectStyle?: string;
    tintColor?: string | null;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-class={[fallbackClassName, className].filter(Boolean).join(" ")}
      data-glass={glassEffectStyle}
      data-tint={tintColor === null ? "none" : (tintColor ?? "theme")}
      style={style}
    >
      {children}
    </div>
  ),
}));

import { MirrorKeyStrip } from "./MirrorChromeSurface";

// The native menu is a view the platform draws; its JS module is not a web
// dependency, so tests stand in a passthrough that keeps its trigger.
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

const RECT = { x: 0, y: 496, width: 712, height: 48 };

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(props?: Partial<ComponentProps<typeof MirrorKeyStrip>>) {
      await act(async () =>
        root.render(
          <MirrorKeyStrip
            rect={RECT}
            disabled={false}
            onPress={() => {}}
            onHide={() => {}}
            hideLabel="Hide keyboard"
            hideIcon={{ ios: "keyboard.chevron.compact.down", android: "keyboard_hide" }}
            {...props}
          />,
        ),
      );
    },
    strip() {
      return container.querySelector<HTMLElement>('[aria-label="Key row"]');
    },
    scroll() {
      return container.querySelector<HTMLElement>('[data-scroll="true"]');
    },
    keyButtons() {
      const scroll = this.scroll();
      return scroll ? [...scroll.querySelectorAll<HTMLButtonElement>("button")] : [];
    },
    hideButton() {
      return container.querySelector<HTMLButtonElement>('button[aria-label="Hide keyboard"]');
    },
    fade(side: "left" | "right") {
      return container.querySelector<HTMLElement>(`[data-testid="mirror-key-strip-fade-${side}"]`);
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

test("the seven base keys stay in reading order and each sends its exact HID usage once", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const base = [
      "Escape key",
      "Tab key",
      "Arrow left key",
      "Arrow down key",
      "Arrow up key",
      "Arrow right key",
      "Return key",
    ];
    const buttons = screen
      .keyButtons()
      .filter((button) => base.includes(button.getAttribute("aria-label") ?? ""));
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual(base);
    // The short faces stay one row item each; the accessible name is the word.
    expect(buttons.map((button) => button.textContent)).toEqual([
      "esc",
      "tab",
      "←",
      "↓",
      "↑",
      "→",
      "⏎",
    ]);
    for (const button of buttons) {
      expect(button.getAttribute("data-target")).toContain("shrink-0");
      act(() => button.click());
    }
    // One press, one exact usage: the existing HID key path's own numbers,
    // with no latched modifiers.
    expect(onPress.mock.calls).toEqual([
      [41, 0],
      [43, 0],
      [80, 0],
      [81, 0],
      [82, 0],
      [79, 0],
      [40, 0],
    ]);
  } finally {
    await screen.dispose();
  }
});

test("stays a single horizontal row: no wrap, return never orphaned", async () => {
  const screen = setup();
  try {
    await screen.mount();
    // One sideways scroller, never a wrapping column.
    expect(screen.scroll()?.getAttribute("data-horizontal")).toBe("true");
    const stripClass = screen.strip()?.getAttribute("data-class") ?? "";
    expect(stripClass).toContain("flex-row");
    expect(stripClass).not.toContain("flex-wrap");
    expect(stripClass).not.toContain("flex-col");
    // Every key refuses to shrink into a second line: return rides the same row.
    const buttons = screen.keyButtons();
    expect(buttons.length).toBeGreaterThanOrEqual(7);
    for (const button of buttons) {
      expect(button.getAttribute("data-target")).toContain("shrink-0");
    }
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toContain("Return key");
  } finally {
    await screen.dispose();
  }
});

test("pins the hide action far-right outside the scroll content", async () => {
  const onHide = vi.fn();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onHide, onPress });
    const hide = screen.hideButton();
    expect(hide).not.toBeNull();
    // Outside the scroller: sideways keys can never push it off or under.
    expect(screen.scroll()?.contains(hide)).toBe(false);
    // Last in the row, wrapped so the flex-1 scroller never squeezes it.
    const buttons = [...screen.strip()!.querySelectorAll("button")];
    expect(buttons[buttons.length - 1]).toBe(hide);
    expect(hide?.parentElement?.getAttribute("data-class")).toContain("shrink-0");
    // The pinned target keeps 8 pt off the scroller: the row's 4 pt gap plus
    // this 4 pt padding, so the last key and its chevron never touch it.
    expect(hide?.parentElement?.getAttribute("data-class")).toContain("pl-1");
    act(() => hide!.click());
    expect(onHide).toHaveBeenCalledOnce();
    expect(onPress).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("draws at the given rect above the open IME, on untinted native glass", async () => {
  const screen = setup();
  try {
    await screen.mount();
    const style = screen.strip()?.style;
    expect(style?.left).toBe("0px");
    expect(style?.top).toBe("496px");
    expect(style?.width).toBe("712px");
    expect(style?.height).toBe("48px");
    expect(style?.position).toBe("absolute");
    // The row's surface is the shared GlassSurface with the system's regular
    // material and no app tint, so it reads as glass over the picture instead
    // of a flat dark strip.
    expect(screen.strip()?.getAttribute("data-glass")).toBe("regular");
    expect(screen.strip()?.getAttribute("data-tint")).toBe("none");
  } finally {
    await screen.dispose();
  }
});

test("disabled without a grant: every key refuses and sends nothing", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ disabled: true, onPress });
    const buttons = screen.keyButtons();
    expect(buttons.length).toBeGreaterThanOrEqual(7);
    for (const button of buttons) {
      expect(button.disabled).toBe(true);
      expect(button.getAttribute("aria-disabled")).toBe("true");
      act(() => button.click());
    }
    expect(onPress).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("a narrow row keeps the toggle off the keys, pads the last key and fades the edge it scrolls toward", async () => {
  const screen = setup();
  try {
    // The narrowest place the row draws: a 320 pt strip in the Galaxy's
    // 48 dp key row, the keyboard's hide toggle pinned at its end. The text
    // path exists there, so Paste is the row's last key, after the pad.
    const stripWidth = 320;
    await screen.mount({
      rect: { x: 0, y: 700, width: stripWidth, height: 48 },
      // Paste is the row's last key only when the screen offers a text path.
      onPasteText: () => {},
    });
    const scroll = screen.scroll()!;
    const hide = screen.hideButton()!;
    // The toggle is the scroller's sibling, never over a key.
    expect(scroll.contains(hide)).toBe(false);
    // The scroller shrinks to the strip's width instead of sizing to its keys,
    // so the row can never run under the pinned toggle.
    expect(scrollHandlers.props.style?.flexShrink).toBe(1);
    // The content reserves the fade's own width after the last key.
    expect(scrollHandlers.props.contentContainerStyle?.paddingRight).toBe(18);
    // The last key is the last thing in the scroller: only the pad follows it.
    const keys = screen.keyButtons();
    expect(keys[keys.length - 1]?.getAttribute("aria-label")).toBe("Paste from clipboard");
    // Nothing is measured yet, so no edge claims a key is hidden.
    expect(screen.fade("left")).toBeNull();
    expect(screen.fade("right")).toBeNull();
    // px-2 at both ends, the row's 4 pt gap, and the 48 dp Android toggle.
    const viewport = stripWidth - 8 * 2 - 4 - 48;
    const content = 1200;
    await act(async () => {
      scrollHandlers.props.onLayout?.({
        nativeEvent: { layout: { width: viewport, height: 48 } },
      });
      scrollHandlers.props.onContentSizeChange?.(content, 48);
    });
    // Keys continue past the right edge, and the fade with its chevron says so.
    expect(screen.fade("left")).toBeNull();
    expect(screen.fade("right")?.textContent).toBe("›");
    expect(screen.fade("right")?.style.width).toBe("18px");
    // At the end offset the content's right edge meets the viewport's: the
    // last key ends the reserved pad inside it, and the right fade turns off.
    const endOffset = content - viewport;
    await act(async () => {
      scrollHandlers.props.onScroll?.({ nativeEvent: { contentOffset: { x: endOffset, y: 0 } } });
    });
    expect(screen.fade("left")).not.toBeNull();
    expect(screen.fade("right")).toBeNull();
    const pad = scrollHandlers.props.contentContainerStyle?.paddingRight ?? 0;
    const lastKeyRight = content - endOffset - pad;
    expect(lastKeyRight).toBe(viewport - 18);
    expect(lastKeyRight).toBeLessThan(viewport);
  } finally {
    await screen.dispose();
  }
});

test("keeps the rail's side clear: leading in book posture, trailing in flat", async () => {
  const screen = setup();
  try {
    // Book: the rail is on the leading edge, so the FIRST key needs the room.
    await screen.mount({ railClearance: { left: 64, right: 0 } });
    expect(scrollHandlers.props.contentContainerStyle?.paddingLeft).toBe(64);
    expect(scrollHandlers.props.contentContainerStyle?.paddingRight).toBe(18);
    await act(async () => {
      scrollHandlers.props.onLayout?.({
        nativeEvent: { layout: { width: 200, height: 48 } },
      });
      scrollHandlers.props.onContentSizeChange?.(1200, 48);
      scrollHandlers.props.onScroll?.({ nativeEvent: { contentOffset: { x: 100, y: 0 } } });
    });
    // The chevron starts after the rail's clearance, never under it.
    expect(screen.fade("left")?.style.left).toBe("64px");
    // Flat: the rail is trailing, the row keeps its end pad plus the rail.
    await screen.mount({ railClearance: { left: 0, right: 92 } });
    expect(scrollHandlers.props.contentContainerStyle?.paddingLeft).toBe(0);
    expect(scrollHandlers.props.contentContainerStyle?.paddingRight).toBe(18 + 92);
    await act(async () => {
      scrollHandlers.props.onLayout?.({
        nativeEvent: { layout: { width: 200, height: 48 } },
      });
      scrollHandlers.props.onContentSizeChange?.(1200, 48);
    });
    expect(screen.fade("right")?.style.right).toBe("92px");
  } finally {
    await screen.dispose();
  }
});
