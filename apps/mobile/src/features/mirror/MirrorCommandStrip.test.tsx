/**
 * The command strip's contract: one-key modifiers, exact HID usages, paste
 * gating, a disabled strip refusing everything, and a hold that repeats only
 * after the last send settled and ends on every exit.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const clipboardRead = vi.hoisted(() => vi.fn<() => Promise<string>>());
const appState = vi.hoisted(() => ({ listeners: new Set<(state: string) => void>() }));
/** Press-feedback timings the key buttons start, and the platform's motion ask. */
const pressMotion = vi.hoisted(() => ({
  reduce: false,
  timings: [] as { toValue: number; duration: number }[],
}));
/** The live ScrollView props, so a case can drive its layout and scroll events. */
const scrollHandlers = vi.hoisted(() => ({
  props: {} as {
    onLayout?: (event: unknown) => void;
    onContentSizeChange?: (width: number) => void;
    onScroll?: (event: unknown) => void;
    contentContainerStyle?: { paddingRight?: number };
  },
}));
vi.mock("expo-clipboard", () => ({ getStringAsync: () => clipboardRead() }));
vi.mock("react-native", () => ({
  Animated: {
    createAnimatedComponent: <T,>(component: T) => component,
    Value: class {
      current: number;
      constructor(initial: number) {
        this.current = initial;
      }
      setValue(value: number) {
        this.current = value;
      }
      stopAnimation() {}
      interpolate() {
        return {};
      }
    },
    timing: (_value: unknown, config: { toValue: number; duration: number }) => ({
      start: () => pressMotion.timings.push({ toValue: config.toValue, duration: config.duration }),
    }),
  },
  Easing: { out: (easing: unknown) => easing, quad: "quad" },
  AccessibilityInfo: {
    isReduceMotionEnabled: async () => pressMotion.reduce,
    addEventListener: () => ({ remove() {} }),
  },
  AppState: {
    currentState: "active",
    addEventListener: (_type: string, listener: (state: string) => void) => {
      appState.listeners.add(listener);
      return { remove: () => appState.listeners.delete(listener) };
    },
  },
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    testID,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    testID?: string;
  }) => (
    <div role={accessibilityRole} aria-label={accessibilityLabel} data-testid={testID}>
      {children}
    </div>
  ),
  ScrollView: (props: {
    children?: ReactNode;
    onLayout?: (event: unknown) => void;
    onContentSizeChange?: (width: number) => void;
    onScroll?: (event: unknown) => void;
    contentContainerStyle?: { paddingRight?: number };
  }) => {
    scrollHandlers.props = props;
    return <div data-scroll="true">{props.children}</div>;
  },
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    accessibilityValue,
    accessibilityHint,
    className,
    disabled,
    onPress,
    onPressIn,
    onPressOut,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { disabled?: boolean; selected?: boolean };
    accessibilityValue?: { text?: string };
    accessibilityHint?: string;
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
    onPressIn?: () => void;
    onPressOut?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-hint={accessibilityHint}
      aria-selected={accessibilityState?.selected ?? false}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-valuetext={accessibilityValue?.text}
      data-target={className}
      disabled={disabled}
      onMouseDown={disabled ? undefined : onPressIn}
      onMouseUp={disabled ? undefined : onPressOut}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));

import { MirrorCommandStrip } from "./MirrorCommandStrip";

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  let mounted = true;
  const buttons = () => [...container.querySelectorAll<HTMLButtonElement>("button")];
  const button = (label: string) => {
    const found = buttons().find((entry) => entry.getAttribute("aria-label") === label);
    if (found === undefined) throw new Error(`no button labelled ${label}`);
    return found;
  };
  return {
    async mount(props?: Partial<ComponentProps<typeof MirrorCommandStrip>>) {
      await act(async () =>
        root.render(<MirrorCommandStrip disabled={false} onPress={() => {}} {...props} />),
      );
    },
    buttons,
    button,
    fade(side: "left" | "right") {
      return container.querySelector(`[data-testid="mirror-key-strip-fade-${side}"]`);
    },
    letterKey(letter: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-valuetext="${letter}"]`);
    },
    functionKey(n: number) {
      const found = container.querySelector<HTMLButtonElement>(`button[aria-valuetext="F${n}"]`);
      if (found === null) throw new Error(`no function key F${n}`);
      return found;
    },
    async dispose() {
      if (!mounted) return;
      mounted = false;
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

const COMMAND = 1 << 20;

/** A finger down on the key: the strip starts its hold clock. */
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

test("a key press shrinks over 140 ms and leaves at once under reduced motion", async () => {
  pressMotion.reduce = false;
  pressMotion.timings.length = 0;
  const screen = setup();
  try {
    await screen.mount();
    const command = screen.button("Command key");
    await pressIn(command);
    expect(pressMotion.timings).toEqual([{ toValue: 0.96, duration: 140 }]);
    await release(command);
    expect(pressMotion.timings[1]).toEqual({ toValue: 1, duration: 140 });
    // A held key's auto-repeat is more onPress, never another onPressIn: the
    // press timing is not restarted per repeat.
    const repeat = screen.button("Arrow left key");
    pressMotion.timings.length = 0;
    await pressIn(repeat);
    expect(pressMotion.timings).toHaveLength(1);
    act(() => {
      repeat.click();
      repeat.click();
      repeat.click();
    });
    expect(pressMotion.timings).toHaveLength(1);
  } finally {
    await screen.dispose();
  }
  // Reduced motion keeps the instant tint only: no timing is ever started.
  pressMotion.reduce = true;
  pressMotion.timings.length = 0;
  const still = setup();
  try {
    await still.mount();
    const command = still.button("Command key");
    await pressIn(command);
    await release(command);
    expect(pressMotion.timings).toEqual([]);
  } finally {
    await still.dispose();
    pressMotion.reduce = false;
  }
});

test("latches modifiers onto exactly one key and clears them", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const command = screen.button("Command key");
    const shift = screen.button("Shift key");
    expect(command.getAttribute("aria-selected")).toBe("false");
    act(() => command.click());
    act(() => shift.click());
    // A modifier only arms the next key; it sends nothing by itself.
    expect(onPress).not.toHaveBeenCalled();
    expect(command.getAttribute("aria-selected")).toBe("true");
    expect(shift.getAttribute("aria-selected")).toBe("true");
    act(() => screen.button("Tab key").click());
    expect(onPress.mock.calls).toEqual([[43, (1 << 20) | (1 << 17)]]);
    expect(command.getAttribute("aria-selected")).toBe("false");
    expect(shift.getAttribute("aria-selected")).toBe("false");
    // The latch is gone: the next key is plain.
    act(() => screen.button("Tab key").click());
    expect(onPress.mock.calls[1]).toEqual([43, 0]);
  } finally {
    await screen.dispose();
  }
});

test("shows the shortcut letters only while a modifier is latched", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    // No latch: no letters and no space; the strip stays the compact set.
    expect(screen.letterKey("C")).toBeNull();
    expect(screen.buttons().some((b) => b.getAttribute("aria-label") === "Space key")).toBe(false);
    act(() => screen.button("Command key").click());
    const letters = ["C", "V", "X", "Z", "A", "S", "F", "T", "W", "Q", "N"];
    for (const letter of letters) expect(screen.letterKey(letter)).not.toBeNull();
    // Command C: the letter carries the latch and the row folds away again.
    act(() => screen.letterKey("C")?.click());
    expect(onPress.mock.calls).toEqual([[6, 1 << 20]]);
    expect(screen.letterKey("C")).toBeNull();
    // Command Shift Z, then Command Space: each latch rides exactly one key.
    act(() => screen.button("Command key").click());
    act(() => screen.button("Shift key").click());
    act(() => screen.letterKey("Z")?.click());
    act(() => screen.button("Command key").click());
    act(() => screen.button("Space key").click());
    expect(onPress.mock.calls.slice(1)).toEqual([
      [29, (1 << 20) | (1 << 17)],
      [44, 1 << 20],
    ]);
    // Releasing the only modifier folds the row without sending anything.
    act(() => screen.button("Control key").click());
    expect(screen.letterKey("A")).not.toBeNull();
    act(() => screen.button("Control key").click());
    expect(screen.letterKey("A")).toBeNull();
    expect(onPress).toHaveBeenCalledTimes(3);
  } finally {
    await screen.dispose();
  }
});

test("reports the exact HID usage of every function key", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    for (let n = 1; n <= 12; n++) act(() => screen.functionKey(n).click());
    expect(onPress.mock.calls).toEqual([
      [58, 0],
      [59, 0],
      [60, 0],
      [61, 0],
      [62, 0],
      [63, 0],
      [64, 0],
      [65, 0],
      [66, 0],
      [67, 0],
      [68, 0],
      [69, 0],
    ]);
  } finally {
    await screen.dispose();
  }
});

test("reports the exact HID usage of the navigation keys", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    for (const [label, usage] of [
      ["Forward delete key", 76],
      ["Home key", 74],
      ["End key", 77],
      ["Page up key", 75],
      ["Page down key", 78],
    ] as const) {
      act(() => screen.button(label).click());
      expect(onPress).toHaveBeenLastCalledWith(usage, 0);
    }
  } finally {
    await screen.dispose();
  }
});

test("leaves paste out when no text sender exists", async () => {
  clipboardRead.mockReset().mockResolvedValue("hello");
  const screen = setup();
  try {
    await screen.mount();
    // A dead grey key must not ship: with no sender the key is not drawn.
    expect(
      screen.buttons().some((entry) => entry.getAttribute("aria-label") === "Paste from clipboard"),
    ).toBe(false);
    expect(clipboardRead).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("delivers the clipboard text to the supplied sender", async () => {
  clipboardRead.mockReset().mockResolvedValue("hello");
  const onPasteText = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPasteText });
    await act(async () => {
      screen.button("Paste from clipboard").click();
    });
    expect(clipboardRead).toHaveBeenCalledTimes(1);
    expect(onPasteText).toHaveBeenCalledWith("hello");
  } finally {
    await screen.dispose();
  }
});

test("refuses paste while the strip is disabled", async () => {
  clipboardRead.mockReset().mockResolvedValue("hello");
  const onPasteText = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ disabled: true, onPasteText });
    const paste = screen.button("Paste from clipboard");
    expect(paste.disabled).toBe(true);
    act(() => paste.click());
    expect(clipboardRead).not.toHaveBeenCalled();
    expect(onPasteText).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("a disabled strip refuses every press and latches nothing", async () => {
  clipboardRead.mockReset().mockResolvedValue("hello");
  const onPress = vi.fn();
  const onPasteText = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ disabled: true, onPress, onPasteText });
    const buttons = screen.buttons();
    expect(buttons.length).toBeGreaterThan(0);
    for (const button of buttons) {
      expect(button.disabled).toBe(true);
      act(() => button.click());
    }
    expect(onPress).not.toHaveBeenCalled();
    expect(onPasteText).not.toHaveBeenCalled();
    expect(clipboardRead).not.toHaveBeenCalled();
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

test("a quick tap sends one key and starts no repeat", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(200);
    await release(left);
    expect(onPress.mock.calls).toEqual([[80, 0]]);
    // Past the hold delay: the released tap left no timer behind.
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a held navigation key repeats with its latched modifier until release", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    act(() => screen.button("Command key").click());
    const left = screen.button("Arrow left key");
    await pressIn(left);
    // A slow tap is still one press: nothing before the hold delay.
    await advance(399);
    expect(onPress).not.toHaveBeenCalled();
    await advance(1);
    const signal = expect.any(AbortSignal);
    expect(onPress.mock.calls).toEqual([[80, COMMAND, signal]]);
    await advance(82);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(1);
    await advance(83);
    // Every repeat is a complete tap carrying the same latch.
    expect(onPress.mock.calls).toEqual([
      [80, COMMAND, signal],
      [80, COMMAND, signal],
      [80, COMMAND, signal],
    ]);
    await release(left);
    // The release is not a second tap, and the hold spent the latch once.
    expect(onPress).toHaveBeenCalledTimes(3);
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("false");
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(3);
    // A key outside the repeating row still works after a hold.
    await act(async () => screen.button("F1 key").click());
    expect(onPress).toHaveBeenCalledTimes(4);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("waits for a slow send before the next repeat instead of queueing", async () => {
  vi.useFakeTimers();
  const pending: Array<(value: string | null) => void> = [];
  const onPress = vi.fn(
    () =>
      new Promise<string | null>((resolve) => {
        pending.push(resolve);
      }),
  );
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    // The Mac has not answered: no second send is stacked behind the first.
    await advance(500);
    expect(onPress).toHaveBeenCalledTimes(1);
    await act(async () => pending[0]?.(null));
    await advance(83);
    expect(onPress).toHaveBeenCalledTimes(2);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("release drops a stalled repeat down but completes an owed up", async () => {
  vi.useFakeTimers();
  const screen = setup();
  try {
    for (const stallDown of [true, false]) {
      const edges: string[] = [];
      const gate = Promise.withResolvers<void>();
      const onPress = vi.fn(async (_usage: number, _modifiers: number, signal?: AbortSignal) => {
        if (stallDown) await gate.promise;
        if (signal?.aborted) return null;
        edges.push("down");
        if (!stallDown) await gate.promise;
        edges.push("up");
        return null;
      });
      await screen.mount({ onPress });
      const key = screen.button("Forward delete key");
      await pressIn(key);
      await advance(1000);
      expect(onPress).toHaveBeenCalledTimes(1);
      await release(key);
      gate.resolve();
      await advance(500);
      expect(edges).toEqual(stallDown ? [] : ["down", "up"]);
      expect(onPress).toHaveBeenCalledTimes(1);
    }
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a late answer to the last hold leaves the next hold running", async () => {
  vi.useFakeTimers();
  const pending: Array<(value: string | null) => void> = [];
  const onPress = vi.fn(
    (_usage: number) => new Promise<string | null>((resolve) => pending.push(resolve)),
  );
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    await release(left);
    await pressIn(screen.button("Arrow right key"));
    await act(async () => pending[0]?.(null));
    await advance(400);
    expect(onPress.mock.calls.map(([usage]) => usage)).toEqual([80, 79]);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a failed send ends the repeat", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn(async () => "The Mac refused the key");
  const screen = setup();
  try {
    await screen.mount({ onPress });
    act(() => screen.button("Command key").click());
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    await advance(1000);
    expect(onPress).toHaveBeenCalledTimes(1);
    await release(left);
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("false");
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("a hold ends when the app leaves the foreground or the row disables", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    act(() => {
      for (const listener of appState.listeners) listener("background");
    });
    await advance(1000);
    expect(onPress).toHaveBeenCalledTimes(1);
    // Back in front: a new hold repeats...
    act(() => {
      for (const listener of appState.listeners) listener("active");
    });
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(2);
    // ...and stops the moment the row is disabled.
    await screen.mount({ onPress, disabled: true });
    await advance(1000);
    expect(onPress).toHaveBeenCalledTimes(2);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("unmounting the strip ends the hold", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(400);
    expect(onPress).toHaveBeenCalledTimes(1);
    await screen.dispose();
    await advance(1000);
    expect(onPress).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("Return, and every key under a screen reader, stay one press", async () => {
  vi.useFakeTimers();
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const back = screen.button("Return key");
    await pressIn(back);
    await advance(2000);
    expect(onPress).not.toHaveBeenCalled();
    await release(back);
    expect(onPress.mock.calls).toEqual([[40, 0]]);
    // A screen reader drives the arrows one press at a time too.
    await screen.mount({ onPress, screenReader: true });
    const left = screen.button("Arrow left key");
    await pressIn(left);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(1);
    await release(left);
    expect(onPress.mock.calls).toEqual([
      [40, 0],
      [80, 0],
    ]);
    await advance(2000);
    expect(onPress).toHaveBeenCalledTimes(2);
  } finally {
    await screen.dispose();
    vi.useRealTimers();
  }
});

test("fades only the edge the row can still scroll toward", async () => {
  const screen = setup();
  const fade = screen.fade.bind(screen);
  try {
    await screen.mount();
    // The trailing pad keeps the last key whole at the end of the row.
    expect(scrollHandlers.props.contentContainerStyle?.paddingRight).toBe(18);
    // Before a measurement nothing claims a key is hidden past an edge.
    expect(fade("left")).toBeNull();
    expect(fade("right")).toBeNull();
    await act(async () => {
      scrollHandlers.props.onLayout?.({ nativeEvent: { layout: { width: 320 } } });
      scrollHandlers.props.onContentSizeChange?.(900);
    });
    // Content wider than the viewport: only the right edge hides keys, and
    // its chevron says which way the row continues.
    expect(fade("left")).toBeNull();
    expect(fade("right")?.textContent).toBe("›");
    await act(async () => {
      scrollHandlers.props.onScroll?.({ nativeEvent: { contentOffset: { x: 120 } } });
    });
    // Partway in, both edges continue the row.
    expect(fade("left")?.textContent).toBe("‹");
    expect(fade("right")?.textContent).toBe("›");
    await act(async () => {
      scrollHandlers.props.onScroll?.({ nativeEvent: { contentOffset: { x: 580 } } });
    });
    // At the end only the left edge is left to return to.
    expect(fade("left")).not.toBeNull();
    expect(fade("right")).toBeNull();
    // A row that fits fades neither edge, even from the middle.
    await act(async () => {
      scrollHandlers.props.onContentSizeChange?.(200);
      scrollHandlers.props.onScroll?.({ nativeEvent: { contentOffset: { x: 0 } } });
    });
    expect(fade("left")).toBeNull();
    expect(fade("right")).toBeNull();
  } finally {
    await screen.dispose();
  }
});
