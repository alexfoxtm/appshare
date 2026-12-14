// @vitest-environment jsdom

/**
 * The compact key row's own contract: seven named 44/48 targets in reading
 * order, each reporting its exact HID usage, and a disabled row refusing
 * every press. The card decides when the row exists; the session owns the
 * native send path.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
  }: ComponentProps<typeof import("react-native").View>) => (
    <div role={accessibilityRole} aria-label={accessibilityLabel}>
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
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));

import { MirrorKeyRow } from "./MirrorKeyRow";

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  return {
    async mount(props?: Partial<ComponentProps<typeof MirrorKeyRow>>) {
      await act(async () =>
        root.render(<MirrorKeyRow disabled={false} onPress={() => {}} {...props} />),
      );
    },
    buttons() {
      return [...container.querySelectorAll<HTMLButtonElement>("button")];
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

test("draws seven named 44/48 targets that report their exact HID usage", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ onPress });
    const buttons = screen.buttons();
    expect(buttons.map((button) => button.getAttribute("aria-label"))).toEqual([
      "Escape key",
      "Tab key",
      "Arrow left key",
      "Arrow down key",
      "Arrow up key",
      "Arrow right key",
      "Return key",
    ]);
    for (const button of buttons) {
      expect(button.getAttribute("data-target")).toContain("min-h-[44px]");
      expect(button.getAttribute("data-target")).toContain("min-w-[44px]");
      expect(button.getAttribute("data-target")).toContain("android:min-h-[48px]");
      expect(button.getAttribute("data-target")).toContain("android:min-w-[48px]");
      // Neon spec §6.1: the tonal key fill with the 12 dp radius, never a pill.
      expect(button.getAttribute("data-target")).toContain("rounded-[12px]");
      expect(button.getAttribute("data-target")).toContain("bg-[#26272B]");
      expect(button.getAttribute("data-target")).not.toContain("rounded-full");
      act(() => button.click());
    }
    expect(onPress.mock.calls).toEqual([[41], [43], [80], [81], [82], [79], [40]]);
  } finally {
    await screen.dispose();
  }
});

test("a disabled row marks every key disabled and sends nothing", async () => {
  const onPress = vi.fn();
  const screen = setup();
  try {
    await screen.mount({ disabled: true, onPress });
    const buttons = screen.buttons();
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
