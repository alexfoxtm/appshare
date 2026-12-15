/**
 * The Duo's right rail on its own (rail spec §3.3, §4.4): exact rect, order,
 * item set, disabled states, the help fold, and the picture staying left.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
  View: ({
    children,
    style,
    className,
    testID,
  }: {
    children?: ReactNode;
    style?: object;
    className?: string;
    testID?: string;
  }) => (
    <div data-testid={testID} data-class={className} style={style}>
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
    style,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { disabled?: boolean; selected?: boolean };
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
    style?: object;
  }) => (
    <button
      type="button"
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-selected={accessibilityState?.selected}
      data-class={className}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
      style={style as object | undefined}
    >
      {children}
    </button>
  ),
  ScrollView: ({
    children,
    contentContainerStyle,
  }: {
    children?: ReactNode;
    contentContainerStyle?: { alignItems?: string; gap?: number };
  }) => (
    <div
      data-scroll="true"
      data-align={contentContainerStyle?.alignItems}
      data-gap={contentContainerStyle?.gap}
    >
      {children}
    </div>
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
    style?: object;
    className?: string;
    testID?: string;
  }) => (
    <div data-testid={testID} data-class={className} style={style}>
      {children}
    </div>
  ),
}));

vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
  ),
}));

vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));

import type { MirrorRect } from "./mirrorLayout";
import { deriveMirrorChrome } from "./mirrorChrome";
import { MirrorDuoRail } from "./MirrorChromeSurface";

type RailProps = Parameters<typeof MirrorDuoRail>[0];
type Insets = { top: number; bottom: number; left: number; right: number };

/** The Duo grammar from the spec: an iOS window with a vertical division. */
function duoChrome(
  input: {
    window?: { width: number; height: number };
    safeArea?: Insets;
    hingeX?: number;
    keyboardReservedHeight?: number;
  } = {},
) {
  const window = input.window ?? { width: 900, height: 1350 };
  const safeArea = input.safeArea ?? { top: 32, bottom: 20, left: 0, right: 0 };
  return deriveMirrorChrome({
    window,
    safeArea,
    platform: "ios",
    hinge: {
      orientation: "vertical",
      bent: true,
      rect: { x: input.hingeX ?? 446, y: 0, width: 8, height: window.height },
    },
    keyboardReservedHeight: input.keyboardReservedHeight ?? 0,
  });
}

function overlaps(a: MirrorRect, b: MirrorRect) {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const noop = () => {};
  return {
    container,
    async mount(rect: MirrorRect, extra: Partial<RailProps> = {}) {
      const props: RailProps = {
        rect,
        displayName: "Studio Display",
        displayDisabled: false,
        onOpenDisplay: noop,
        onDisconnect: noop,
        onHelp: noop,
        onOverflow: noop,
        helpVisible: true,
        keyboard: { checked: false, disabled: false, onToggle: noop },
        ...extra,
      };
      await act(async () => root.render(<MirrorDuoRail {...props} />));
    },
    surface() {
      const element = container.querySelector<HTMLElement>('[data-testid="mirror-chrome"]');
      if (element === null) throw new Error("The Duo rail was not rendered");
      return element;
    },
    rect() {
      const surface = this.surface();
      return {
        x: Number.parseFloat(surface.style.left || "0"),
        y: Number.parseFloat(surface.style.top || "0"),
        width: Number.parseFloat(surface.style.width || "0"),
        height: Number.parseFloat(surface.style.maxHeight || surface.style.height || "0"),
      };
    },
    buttons() {
      return [...this.surface().querySelectorAll<HTMLButtonElement>("button")];
    },
    button(label: string) {
      return this.buttons().find((button) => button.getAttribute("aria-label") === label) ?? null;
    },
    /** The rail's children in draw order: a button label or `divider`. */
    items() {
      const scope =
        this.surface().querySelector<HTMLElement>('[data-scroll="true"]') ?? this.surface();
      return [...scope.querySelectorAll<HTMLElement>("button, div")].map((element) =>
        element.tagName === "BUTTON"
          ? element.getAttribute("aria-label")
          : element.getAttribute("data-class")?.includes("h-px")
            ? "divider"
            : element.tagName,
      );
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

test("draws the 56 pt pill at the exact Duo rail rect under the status pill", async () => {
  const chrome = duoChrome();
  expect(chrome.duoRail).toEqual({ x: 836, y: 72, width: 56, height: 274 });
  const screen = setup();
  try {
    await screen.mount(chrome.duoRail!);
    expect(screen.rect()).toEqual({ x: 836, y: 72, width: 56, height: 274 });
    const surface = screen.surface();
    expect(surface.style.position).toBe("absolute");
    expect(surface.style.borderRadius).toBe("28px");
    // 6 pt padding each side: 56 - 12 leaves the exact 44 pt button column.
    expect(surface.getAttribute("data-class")).toContain("px-1.5");
    expect(surface.getAttribute("data-class")).toContain("py-1.5");
    // The scrolling column carries the centering on its content container.
    const scroll = surface.querySelector<HTMLElement>('[data-scroll="true"]');
    expect(scroll?.getAttribute("data-align")).toBe("center");
  } finally {
    await screen.dispose();
  }
});

test("orders X, divider, Display, overflow, help, divider, Keyboard", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome().duoRail!);
    expect(screen.items()).toEqual([
      "Disconnect",
      "divider",
      "Open display options",
      "More options",
      "Gestures and help",
      "divider",
      "Show keyboard",
    ]);
    // Icon-only 44 pt targets drawn by RoundButton's inline size or the
    // display chip's h-11 class; the display chip keeps its text face.
    for (const button of screen.buttons()) {
      const label = button.getAttribute("aria-label") ?? "";
      const className = button.getAttribute("data-class") ?? "";
      const sized =
        className.includes("min-h-[44px]") ||
        className.includes("h-11") ||
        (Number.parseFloat(button.style.height || "0") >= 44 &&
          Number.parseFloat(button.style.width || "0") >= 44);
      expect(sized, label).toBe(true);
      if (label !== "Open display options") {
        expect(button.textContent).toBe("");
      }
    }
  } finally {
    await screen.dispose();
  }
});

test("disables Display and Keyboard from their gates and lets the rest act", async () => {
  const onOpenDisplay = vi.fn();
  const onToggleKeyboard = vi.fn();
  const onOverflow = vi.fn();
  const screen = setup();
  try {
    await screen.mount(duoChrome().duoRail!, {
      displayDisabled: true,
      onOpenDisplay,
      onOverflow,
      keyboard: { checked: false, disabled: true, onToggle: onToggleKeyboard },
    });
    const display = screen.button("Open display options")!;
    const keyboard = screen.button("Show keyboard")!;
    expect(display.disabled).toBe(true);
    expect(display.getAttribute("aria-disabled")).toBe("true");
    expect(keyboard.disabled).toBe(true);
    expect(keyboard.getAttribute("aria-disabled")).toBe("true");
    act(() => {
      display.click();
      keyboard.click();
    });
    expect(onOpenDisplay).not.toHaveBeenCalled();
    expect(onToggleKeyboard).not.toHaveBeenCalled();
    // The rest of the rail stays live.
    act(() => screen.button("More options")!.click());
    expect(onOverflow).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

test("an open keyboard reads Hide keyboard and reports its selected state", async () => {
  const onToggleKeyboard = vi.fn();
  const screen = setup();
  try {
    await screen.mount(duoChrome().duoRail!, {
      keyboard: { checked: true, disabled: false, onToggle: onToggleKeyboard },
    });
    const keyboard = screen.button("Hide keyboard")!;
    expect(keyboard).not.toBeNull();
    expect(keyboard.getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Show keyboard")).toBeNull();
    act(() => keyboard.click());
    expect(onToggleKeyboard).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

test("folds help into overflow when the stack is tight", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome().duoRail!, { helpVisible: false });
    expect(screen.items()).toEqual([
      "Disconnect",
      "divider",
      "Open display options",
      "More options",
      "divider",
      "Show keyboard",
    ]);
    expect(screen.button("Gestures and help")).toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("draws no trailing divider when the Keyboard item is absent", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome().duoRail!, { keyboard: null });
    expect(screen.items()).toEqual([
      "Disconnect",
      "divider",
      "Open display options",
      "More options",
      "Gestures and help",
    ]);
  } finally {
    await screen.dispose();
  }
});

test("the rail stays on the right screen and the picture stays left of it", async () => {
  const cases = [
    {
      window: { width: 900, height: 1350 },
      hingeX: 446,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      rail: { x: 836, y: 72, width: 56, height: 274 },
    },
    {
      window: { width: 1350, height: 900 },
      hingeX: 671,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      rail: { x: 1286, y: 72, width: 56, height: 274 },
    },
    {
      window: { width: 673, height: 841 },
      hingeX: 336,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      rail: { x: 609, y: 72, width: 56, height: 274 },
    },
  ];
  for (const entry of cases) {
    const chrome = duoChrome(entry);
    expect(chrome.duoRail).toEqual(entry.rail);
    // The picture owns the left screen only: it ends at the crease clearance
    // and never reaches the rail's column.
    expect(chrome.content.x).toBe(entry.safeArea.left);
    expect(chrome.content.x + chrome.content.width).toBe(entry.hingeX - 8);
    expect(chrome.content.x + chrome.content.width).toBeLessThanOrEqual(chrome.duoRail!.x);
    expect(overlaps(chrome.content, chrome.duoRail!)).toBe(false);
    const screen = setup();
    try {
      await screen.mount(chrome.duoRail!);
      expect(screen.rect()).toEqual(entry.rail);
    } finally {
      await screen.dispose();
    }
  }
});

test("clamps the pill above an open keyboard without moving its anchor", async () => {
  const chrome = duoChrome({
    window: { width: 673, height: 400 },
    hingeX: 336,
    keyboardReservedHeight: 200,
  });
  // y is still safeTop + 32 + 8; the height is what the IME clamps.
  expect(chrome.duoRail).toEqual({ x: 609, y: 72, width: 56, height: 120 });
  const screen = setup();
  try {
    await screen.mount(chrome.duoRail!);
    expect(screen.rect()).toEqual({ x: 609, y: 72, width: 56, height: 120 });
  } finally {
    await screen.dispose();
  }
});
