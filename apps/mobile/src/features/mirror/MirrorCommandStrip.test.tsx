/**
 * The command strip's contract: sticky modifiers ride exactly one key and
 * clear, the function row reports its exact HID usages, the shortcut letters
 * show only while a modifier is latched, paste is refused
 * without a text sender or a live grant, and a disabled strip refuses every
 * press.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const clipboardRead = vi.hoisted(() => vi.fn<() => Promise<string>>());
vi.mock("expo-clipboard", () => ({ getStringAsync: () => clipboardRead() }));
vi.mock("react-native", () => ({
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div role={accessibilityRole} aria-label={accessibilityLabel}>
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div data-scroll="true">{children}</div>,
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
    letterKey(letter: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-valuetext="${letter}"]`);
    },
    functionKey(n: number) {
      const found = container.querySelector<HTMLButtonElement>(`button[aria-valuetext="F${n}"]`);
      if (found === null) throw new Error(`no function key F${n}`);
      return found;
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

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

test("gates paste off when no text sender exists", async () => {
  clipboardRead.mockReset().mockResolvedValue("hello");
  const screen = setup();
  try {
    await screen.mount();
    const paste = screen.button("Paste from clipboard");
    expect(paste.disabled).toBe(true);
    expect(paste.getAttribute("aria-hint")).toBe("This build cannot send text to the Mac");
    act(() => paste.click());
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
