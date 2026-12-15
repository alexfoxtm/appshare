// @vitest-environment jsdom

/**
 * The keyboard accessory strip's own contract (Neon spec §5): seven named
 * keys in reading order on one horizontally scrolling row — never a second
 * row, never an orphaned return — with the hide action pinned far-right
 * outside the scroll content. Each key carries an accessible name and
 * reports its exact HID usage through the existing key path; without a
 * control grant every key is disabled and sends nothing.
 *
 * When the strip exists is not decided here: the chrome draws it only above
 * the open IME (or from the overflow Keys toggle) and never by default.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  Platform: { OS: "ios", select: (options: { ios?: unknown }) => options.ios },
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
    contentContainerStyle,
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
      const modifiers = new Set(["Control", "Option", "Shift", "Command"]);
      return scroll
        ? [...scroll.querySelectorAll<HTMLButtonElement>("button")].filter(
            (button) => !modifiers.has(button.getAttribute("aria-label") ?? ""),
          )
        : [];
    },
    modifierButtons() {
      const scroll = this.scroll();
      const modifiers = new Set(["Control", "Option", "Shift", "Command"]);
      return scroll
        ? [...scroll.querySelectorAll<HTMLButtonElement>("button")].filter((button) =>
            modifiers.has(button.getAttribute("aria-label") ?? ""),
          )
        : [];
    },
    button(label: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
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

test("draws seven named keys in reading order that each send their exact HID usage once", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const buttons = screen.keyButtons();
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual([
      "Escape key",
      "Tab key",
      "Arrow left key",
      "Arrow down key",
      "Arrow up key",
      "Arrow right key",
      "Return key",
    ]);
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
      expect(button.getAttribute("data-target")).toContain("min-h-[36px]");
      expect(button.getAttribute("data-target")).toContain("android:min-w-[48px]");
      act(() => button.click());
    }
    // One press, one exact usage: the existing HID key path's own numbers.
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
    expect(buttons).toHaveLength(7);
    for (const button of buttons) {
      expect(button.getAttribute("data-target")).toContain("shrink-0");
    }
    expect(buttons[6]?.getAttribute("aria-label")).toBe("Return key");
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
    expect(buttons).toHaveLength(7);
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

test("⌃ ⌥ ⇧ ⌘ lead the row as sticky toggles that ride the next key, then let go", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    expect(screen.modifierButtons().map((button) => button.textContent)).toEqual([
      "⌃",
      "⌥",
      "⇧",
      "⌘",
    ]);
    // No shortcut letters until a modifier is latched.
    expect(screen.button("C")).toBeNull();
    await act(async () => screen.button("Command")?.click());
    await act(async () => screen.button("Tab key")?.click());
    // ⌘Tab: one stroke with the command bit, then the latch lets go.
    expect(onPress.mock.calls).toEqual([[43, 1 << 20]]);
    expect(screen.button("C")).toBeNull();
    await act(async () => screen.button("Command")?.click());
    await act(async () => screen.button("Shift")?.click());
    expect(screen.button("Space key")).not.toBeNull();
    await act(async () => screen.button("C")?.click());
    // ⇧⌘C: both bits ride the letter.
    expect(onPress.mock.calls[1]).toEqual([6, (1 << 20) | (1 << 17)]);
    // Tapping a latched modifier again releases it without sending anything.
    await act(async () => screen.button("Option")?.click());
    await act(async () => screen.button("Option")?.click());
    await act(async () => screen.button("Escape key")?.click());
    expect(onPress.mock.calls[2]).toEqual([41, 0]);
  } finally {
    await screen.dispose();
  }
});
