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
  }: ComponentProps<typeof import("react-native").View> & { className?: string }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-class={className}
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
  ScrollView: ({
    children,
    horizontal,
    contentContainerStyle: _contentContainerStyle,
    keyboardShouldPersistTaps,
  }: {
    children?: ReactNode;
    horizontal?: boolean;
    contentContainerStyle?: unknown;
    keyboardShouldPersistTaps?: string;
  }) => (
    <div
      data-scroll="true"
      data-horizontal={horizontal === true ? "true" : "false"}
      data-persist-taps={keyboardShouldPersistTaps}
    >
      {children}
    </div>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));

import { MirrorKeyStrip } from "./MirrorChromeSurface";

// The native menu is a view the platform draws; its JS module is not a web
// dependency, so tests stand in a passthrough that keeps its trigger.
vi.mock("../../components/ui/Menu", () => ({
  Menu: ({ children }: { children?: ReactNode }) => <>{children}</>,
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
    act(() => hide!.click());
    expect(onHide).toHaveBeenCalledOnce();
    expect(onPress).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("draws at the given rect above the open IME", async () => {
  const screen = setup();
  try {
    await screen.mount();
    const style = screen.strip()?.style;
    expect(style?.left).toBe("0px");
    expect(style?.top).toBe("496px");
    expect(style?.width).toBe("712px");
    expect(style?.height).toBe("48px");
    expect(style?.position).toBe("absolute");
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
