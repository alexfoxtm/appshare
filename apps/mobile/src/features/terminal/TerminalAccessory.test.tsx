/**
 * The accessory's keys must speak their names, and a held arrow must repeat
 * like the Mirror strip's hold: after the delay, on the interval, and never
 * past a release, a scroll, the background, an unmount or a screen reader.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, test, vi } from "vite-plus/test";

const appState = vi.hoisted(() => ({ listeners: new Set<(state: string) => void>() }));
const reader = vi.hoisted(() => ({
  enabled: false,
  listeners: new Set<(enabled: boolean) => void>(),
}));
/** The live ScrollView props, so a case can drag the key row. */
const scroll = vi.hoisted(() => ({ props: {} as { onScrollBeginDrag?: () => void } }));

vi.mock("react-native", () => ({
  AccessibilityInfo: {
    addEventListener: (_type: string, listener: (enabled: boolean) => void) => {
      reader.listeners.add(listener);
      return { remove: () => reader.listeners.delete(listener) };
    },
    isScreenReaderEnabled: async () => reader.enabled,
  },
  AppState: {
    currentState: "active",
    addEventListener: (_type: string, listener: (state: string) => void) => {
      appState.listeners.add(listener);
      return { remove: () => appState.listeners.delete(listener) };
    },
  },
  Platform: { OS: "ios", select: (options: Record<string, unknown>) => options.ios },
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ScrollView: (props: { children?: ReactNode; onScrollBeginDrag?: () => void }) => {
    scroll.props = props;
    return <div data-scroll="true">{props.children}</div>;
  },
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityState,
    disabled,
    onPress,
    onPressIn,
    onPressOut,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { disabled?: boolean; selected?: boolean };
    disabled?: boolean;
    onPress?: () => void;
    onPressIn?: () => void;
    onPressOut?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected ?? false}
      disabled={disabled}
      onMouseDown={disabled ? undefined : onPressIn}
      onMouseUp={disabled ? undefined : onPressOut}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("react-native-keyboard-controller", () => ({
  KeyboardStickyView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("react-native-reanimated", () => ({
  Animated: { View: ({ children }: { children?: ReactNode }) => <div>{children}</div> },
  FadeIn: { duration: () => ({}) },
  useReducedMotion: () => false,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ scale: 1, smallIconSize: 16 }),
}));

import { TerminalAccessory, type TerminalToolbarAction } from "./TerminalAccessory";
import type { TerminalTheme } from "./terminalTheme";

const paletteColor = "#ffffff";
const theme: TerminalTheme = {
  background: "#000000",
  foreground: "#ffffff",
  mutedForeground: "#888888",
  border: "#333333",
  cursorForeground: "#000000",
  cursorBackground: "#ffffff",
  palette: [
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
    paletteColor,
  ],
};

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(props?: Partial<ComponentProps<typeof TerminalAccessory>>) {
      await act(async () =>
        root.render(
          <TerminalAccessory
            hostPlatform="mac"
            terminalTheme={theme}
            pendingModifier={null}
            onPress={() => {}}
            {...props}
          />,
        ),
      );
    },
    button(label: string) {
      const found = [...container.querySelectorAll("button")].find(
        (entry) => entry.getAttribute("aria-label") === label,
      );
      if (!found) throw new Error(`no button labelled ${label}`);
      return found;
    },
    hasButton(label: string) {
      return [...container.querySelectorAll("button")].some(
        (entry) => entry.getAttribute("aria-label") === label,
      );
    },
    async dispose() {
      await act(async () => root.unmount());
    },
  };
}

/** A finger down on the key: the hold clock starts. */
const pressIn = async (button: HTMLButtonElement) =>
  act(async () => {
    button.dispatchEvent(new MouseEvent("mousedown", { bubbles: true }));
  });

/** A finger up: RN fires the press-out, then the gesture's press. */
const release = async (button: HTMLButtonElement) =>
  act(async () => {
    button.dispatchEvent(new MouseEvent("mouseup", { bubbles: true }));
    button.click();
  });

const advance = async (ms: number) =>
  act(async () => {
    await vi.advanceTimersByTimeAsync(ms);
  });

it("names the punctuation keys while keeping their compact glyphs", async () => {
  const screen = setup();
  try {
    await screen.mount();
    for (const [label, glyph] of [
      ["Tilde key", "~"],
      ["Pipe key", "|"],
      ["Slash key", "/"],
      ["Dash key", "-"],
    ] as const) {
      expect(screen.button(label).textContent, label).toBe(glyph);
    }
  } finally {
    await screen.dispose();
  }
});

it("names the arrow, Escape and Tab keys when the route supplies no names", async () => {
  const screen = setup();
  try {
    await screen.mount();
    for (const [label, glyph] of [
      ["Arrow up key", "↑"],
      ["Arrow down key", "↓"],
      ["Arrow left key", "←"],
      ["Arrow right key", "→"],
      ["Escape key", "esc"],
      ["Tab key", "tab"],
    ] as const) {
      expect(screen.button(label).textContent, label).toBe(glyph);
    }
  } finally {
    await screen.dispose();
  }
});

it("names the modifiers and Clear, and keeps the latched modifier selected", async () => {
  const screen = setup();
  try {
    await screen.mount({ pendingModifier: "meta" });
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Control key").getAttribute("aria-selected")).toBe("false");
    expect(screen.hasButton("Clear")).toBe(true);
    // Control is selected only when Control is the latched modifier.
    await screen.mount({ pendingModifier: "ctrl" });
    expect(screen.button("Control key").getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("false");
    // Another host swaps the second modifier: Control then Alt, never the
    // Mac's Option name.
    await screen.mount({ hostPlatform: "windows", pendingModifier: null });
    expect(screen.hasButton("Command key")).toBe(false);
    expect(screen.button("Control key").getAttribute("aria-selected")).toBe("false");
    expect(screen.button("Alt key")).toBeTruthy();
    expect(screen.hasButton("Option key")).toBe(false);
    // On a non-Mac host Alt carries the Meta latch and shows it selected.
    await screen.mount({ hostPlatform: "windows", pendingModifier: "meta" });
    expect(screen.button("Alt key").getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Control key").getAttribute("aria-selected")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

it("keeps a route-supplied key name ahead of the built-in one", async () => {
  const screen = setup();
  try {
    await screen.mount({
      keyLabel: (key) =>
        key === "esc"
          ? "Leave insert mode"
          : key === "up"
            ? "Go up"
            : key === "tilde"
              ? "Custom tilde"
              : undefined,
    });
    expect(screen.button("Leave insert mode").textContent).toBe("esc");
    expect(screen.button("Go up").textContent).toBe("↑");
    expect(screen.button("Custom tilde").textContent).toBe("~");
    // Unnamed keys still fall back to the accessory's own names.
    expect(screen.hasButton("Pipe key")).toBe(true);
    expect(screen.hasButton("Arrow down key")).toBe(true);
  } finally {
    await screen.dispose();
  }
});

test("a quick arrow tap sends one key and starts no repeat", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(200);
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(1);
    expect(onPress.mock.calls[0]?.[0]).toMatchObject({ key: "left" });
    // Past the hold delay: the released tap left no timer behind.
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a held arrow repeats after about 400 ms at about twelve a second until release", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    // A slow tap is still one press: nothing before the hold delay.
    await advance(399);
    expect(onPress).not.toHaveBeenCalled();
    await advance(1);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(82);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(1);
    expect(onPress).toHaveBeenCalledTimes(2);
    await advance(83 * 4);
    expect(onPress).toHaveBeenCalledTimes(6);
    // Every repeat is the same complete key, never a held-down key.
    expect(onPress.mock.calls.map(([action]) => (action as { key: string }).key)).toEqual(
      Array.from({ length: 6 }, () => "left"),
    );
    // The release is not also a tap.
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(6);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(6);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a cancelled hold stops repeating and leaves the next tap live", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    // RN cancels the gesture with a press-out and no press: the hold ends.
    await act(async () => {
      left.dispatchEvent(new MouseEvent("mouseup", { bubbles: true }));
    });
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    // A cancelled hold left no suppression behind: the next quick tap sends once.
    const right = screen.button("Arrow right key");
    await pressIn(right);
    await advance(200);
    await release(right);
    expect(onPress).toHaveBeenCalledTimes(2);
    expect(onPress.mock.calls[1]?.[0]).toMatchObject({ key: "right" });
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(2);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a new arrow hold ends the previous one", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const keys = () => onPress.mock.calls.map(([action]) => (action as { key: string }).key);
  const screen = setup();
  try {
    await screen.mount({ onPress });
    await pressIn(screen.button("Arrow left key"));
    await advance(400);
    expect(keys()).toEqual(["left"]);
    // A second finger on another arrow retires the first hold before it repeats again.
    const right = screen.button("Arrow right key");
    await pressIn(right);
    await advance(399);
    expect(keys()).toEqual(["left"]);
    await advance(1);
    expect(keys()).toEqual(["left", "right"]);
    await advance(83);
    expect(keys()).toEqual(["left", "right", "right"]);
    await release(right);
    await advance(2000);
    expect(keys()).toEqual(["left", "right", "right"]);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a running hold sends through the latest press callback", async () => {
  vi.useFakeTimers();
  const first = vi.fn();
  const second = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress: first });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(200);
    await screen.mount({ onPress: second });
    await advance(200);
    expect(first).not.toHaveBeenCalled();
    expect(second).toHaveBeenCalledTimes(1);
    expect(second.mock.calls[0]?.[0]).toMatchObject({ key: "left" });
    await release(left);
    await advance(2000);
    expect(second).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("keys other than the arrows never repeat", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const tab = screen.button("Tab key");
    await pressIn(tab);
    await advance(2000);
    expect(onPress).not.toHaveBeenCalled();
    await release(tab);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a hold keeps its latched modifier for every repeat and spends the latch once", async () => {
  vi.useFakeTimers();
  // A stateful route: the latch starts armed, the first send spends it, and a
  // hold's repeats carry the modifier captured when the hold started.
  let latch: "ctrl" | "meta" | null = "ctrl";
  const applied: Array<"ctrl" | "meta" | null> = [];
  const onPress = vi.fn((action: TerminalToolbarAction) => {
    if (action.kind !== "send") return;
    applied.push(action.holdModifier !== undefined ? action.holdModifier : latch);
    latch = null;
  });
  const screen = setup();
  try {
    await screen.mount({ onPress, pendingModifier: "ctrl" });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400 + 83 * 2);
    // The whole hold stays Ctrl+arrow, not just its first repeat.
    expect(applied).toEqual(["ctrl", "ctrl", "ctrl"]);
    // The latch was spent exactly once: nothing later inherits it.
    expect(latch).toBeNull();
    await release(left);
    expect(applied).toHaveLength(3);
    await act(async () => screen.button("Arrow right key").click());
    expect(applied.at(-1)).toBeNull();
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a held arrow stops when the row scrolls", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    await act(async () => {
      scroll.props.onScrollBeginDrag?.();
    });
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    // The hold already repeated, so its release sends nothing either.
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a held arrow stops when the app leaves the foreground or the row unmounts", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    await act(async () => {
      for (const listener of appState.listeners) listener("background");
    });
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    // A fresh hold after returning repeats again...
    await act(async () => {
      for (const listener of appState.listeners) listener("active");
    });
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(2);
    await release(left);
    // ...and unmounting the row ends one mid-hold.
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(3);
    await screen.dispose();
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(3);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a screen reader keeps every key one press at a time", async () => {
  vi.useFakeTimers();
  reader.enabled = true;
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    // The reader query settles after mount; flush it before the press.
    await act(async () => {});
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(2000);
    expect(onPress).not.toHaveBeenCalled();
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    reader.enabled = false;
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("turning a screen reader on stops a running hold", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    await act(async () => {});
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    await act(async () => {
      for (const listener of reader.listeners) listener(true);
    });
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    // The released hold was not also a tap; the next key stays one press.
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(1);
    await pressIn(left);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    await release(left);
    expect(onPress).toHaveBeenCalledTimes(2);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});
