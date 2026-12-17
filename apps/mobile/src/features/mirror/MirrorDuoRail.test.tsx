/**
 * The Duo's right rail on its own (rail spec §3.3, §4.4): exact rect, order,
 * item set, disabled states, the help fold, and the picture staying left.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));

/** RoundButton shrinks through Animated.timing; the rail never presses here, it only draws. */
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
  Platform: { OS: "ios" },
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
    onScroll,
  }: {
    children?: ReactNode;
    contentContainerStyle?: { alignItems?: string; gap?: number; paddingRight?: number };
    onScroll?: (event: { nativeEvent: { contentOffset: { y: number } } }) => void;
  }) => (
    <div
      data-scroll="true"
      onScroll={(event) =>
        onScroll?.({ nativeEvent: { contentOffset: { y: event.currentTarget.scrollTop } } })
      }
      data-align={contentContainerStyle?.alignItems}
      data-gap={contentContainerStyle?.gap}
      data-padding-right={contentContainerStyle?.paddingRight}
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

import type { DuoRailLayout } from "../../lib/duoRail";
import type { MirrorRect } from "./mirrorLayout";
import { deriveMirrorChrome, duoRailSlots } from "./mirrorChrome";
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
    metrics?: {
      width: number;
      height: number;
      safeArea: Insets;
      rightBarInsets?: Insets;
    };
  } = {},
) {
  const window = input.window ?? { width: 1350, height: 900 };
  const safeArea = input.safeArea ?? { top: 32, bottom: 20, left: 0, right: 0 };
  return deriveMirrorChrome({
    window,
    safeArea,
    platform: "ios",
    hinge: {
      orientation: "vertical",
      bent: true,
      rect: { x: input.hingeX ?? 671, y: 0, width: 8, height: window.height },
    },
    keyboardReservedHeight: input.keyboardReservedHeight ?? 0,
    footerSize: 44,
    metrics: {
      width: window.width,
      height: window.height,
      safeArea,
      hasHinge: true,
      horizontalSizeClass: "regular",
      verticalBarEdge: "right",
      ...(input.metrics ?? {}),
    },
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
    async mount(chrome: { duoRailLayout: DuoRailLayout | null }, extra: Partial<RailProps> = {}) {
      const props: RailProps = {
        layout: chrome.duoRailLayout!,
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
      const { style } = this.surface();
      return {
        x: Number.parseFloat(style.left),
        y: Number.parseFloat(style.top),
        width: Number.parseFloat(style.width),
        height: Number.parseFloat(style.height),
      };
    },
    padding() {
      const style = this.surface().style;
      return {
        top: Number.parseFloat(style.paddingTop || "0"),
        bottom: Number.parseFloat(style.paddingBottom || "0"),
        left: Number.parseFloat(style.paddingLeft || "0"),
        right: Number.parseFloat(style.paddingRight || "0"),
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
      return [...this.surface().querySelectorAll<HTMLElement>("button, div")]
        .map((element) =>
          element.tagName === "BUTTON"
            ? element.getAttribute("aria-label")
            : element.getAttribute("data-class")?.includes("h-px") || element.style.height === "1px"
              ? "divider"
              : null,
        )
        .filter((item) => item !== null);
    },
    /** What sits in the pinned group under the capsule. */
    footItems() {
      const bottom = this.surface().querySelector<HTMLElement>(
        '[data-testid="mirror-rail-bottom"]',
      );
      return bottom === null
        ? []
        : [...bottom.querySelectorAll<HTMLElement>("button")].map((b) =>
            b.getAttribute("aria-label"),
          );
    },
    /** What sits in the floating capsule at the rail's foot. */
    capsuleItems() {
      const capsule = this.surface().querySelector<HTMLElement>(
        '[data-testid="mirror-rail-capsule"]',
      );
      return capsule === null
        ? []
        : [...capsule.querySelectorAll<HTMLElement>("button")].map((b) =>
            b.getAttribute("aria-label"),
          );
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

test("draws a flush, full-height edge panel with the controls from the safe top", async () => {
  const chrome = duoChrome();
  expect(chrome.duoRail).toEqual({ x: 1294, y: 0, width: 56, height: 900 });
  const screen = setup();
  try {
    await screen.mount(chrome);
    expect(screen.rect()).toEqual({
      x: 1294,
      y: 0,
      width: 56,
      height: 900,
    });
    const surface = screen.surface();
    expect(surface.style.position).toBe("absolute");
    // An edge panel, not a floating pill: square corners and a left hairline.
    expect(surface.style.borderRadius).toBe("0px");
    expect(surface.getAttribute("data-class")).toContain("border-l");
    // The controls start at the safe top and end at the safe bottom, less the
    // 1 pt border GlassSurface draws inside the panel.
    expect(screen.padding()).toEqual({ top: 31, bottom: 19, left: 0, right: 0 });
    const scroll = surface.querySelector<HTMLElement>('[data-scroll="true"]');
    expect(scroll?.getAttribute("data-align")).toBe("center");
    expect(scroll?.getAttribute("data-gap")).toBe("4");
    // The primary actions ride one rounded capsule pinned to the foot.
    const capsule = surface.querySelector<HTMLElement>('[data-testid="mirror-rail-capsule"]')!;
    expect(capsule.style.gap).toBe("4px");
    expect(capsule.style.padding).toBe("4px");
    expect(capsule.style.borderRadius).toBe("26px");
    expect(capsule.style.alignItems).toBe("center");
    // More is the pinned item above the capsule, directly under the pill.
    const more = screen.button("More options")!;
    expect(scroll?.contains(more)).toBe(false);
    expect(capsule.contains(more)).toBe(false);
  } finally {
    await screen.dispose();
  }
});

test("orders More under the pill, then the capsule X, Display, Direct Touch, help, Keyboard", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome(), {
      inputMode: { mode: "directTouch", disabled: false, onSelect: () => {} },
    });
    const items = screen.items();
    // More leads the column; the primary actions follow in the capsule.
    expect(items).toEqual([
      "More options",
      "Disconnect",
      "Open display options",
      "Switch to Trackpad",
      "Gestures and help",
      "divider",
      "Show keyboard",
    ]);
    const capsule = screen
      .surface()
      .querySelector<HTMLElement>('[data-testid="mirror-rail-capsule"]')!;
    for (const label of [
      "Disconnect",
      "Open display options",
      "Switch to Trackpad",
      "Gestures and help",
    ]) {
      expect(capsule.contains(screen.button(label)), label).toBe(true);
    }
    expect(screen.footItems()).toEqual(["Show keyboard"]);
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
    await screen.mount(duoChrome(), {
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

test("with the software keyboard up, Keyboard stays on the rail as Hide keyboard", async () => {
  const onToggleKeyboard = vi.fn();
  const chrome = duoChrome({ keyboardReservedHeight: 400 });
  const screen = setup();
  try {
    await screen.mount(chrome, {
      keyboard: { checked: true, disabled: false, onToggle: onToggleKeyboard },
    });
    // The panel continues behind the IME; Keyboard is the column's last item above it.
    expect(screen.rect()).toEqual({
      x: 1294,
      y: 0,
      width: 56,
      height: 900,
    });
    expect(screen.padding().bottom).toBe(399);
    expect(screen.footItems()).toEqual(["Hide keyboard"]);
    const keyboard = screen.button("Hide keyboard")!;
    expect(keyboard.getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Show keyboard")).toBeNull();
    act(() => keyboard.click());
    expect(onToggleKeyboard).toHaveBeenCalledTimes(1);

    // A viewport that fits less than one target mounts no controls: the
    // resolver refuses a partial column, so nothing is drawn while the
    // layout the menu anchors read keeps its plan.
    const cramped = duoChrome({ keyboardReservedHeight: 850 });
    expect(cramped.duoRailLayout!.first.height).toBe(0);
    await screen.mount(cramped, {
      keyboard: { checked: true, disabled: false, onToggle: onToggleKeyboard },
    });
    expect(screen.container.querySelectorAll("button")).toHaveLength(0);
  } finally {
    await screen.dispose();
  }
});

test("in keys-only mode Keyboard reads Close keys and closes the key row", async () => {
  const onToggleKeyboard = vi.fn();
  const screen = setup();
  try {
    await screen.mount(duoChrome(), {
      keyboard: { checked: true, disabled: false, keysOnly: true, onToggle: onToggleKeyboard },
    });
    // The IME is down, so the pinned control names what it does: close the keys.
    expect(screen.footItems()).toEqual(["Close keys"]);
    expect(screen.button("Hide keyboard")).toBeNull();
    act(() => screen.button("Close keys")!.click());
    expect(onToggleKeyboard).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

test("reports how far the upper column is scrolled, so menus anchor to the drawn buttons", async () => {
  const onScrollOffset = vi.fn();
  const screen = setup();
  try {
    await screen.mount(duoChrome({ keyboardReservedHeight: 700 }), { onScrollOffset });
    const scroller = screen.surface().querySelector<HTMLElement>('[data-scroll="true"]')!;
    act(() => {
      scroller.scrollTop = 40;
      scroller.dispatchEvent(new Event("scroll"));
    });
    expect(onScrollOffset).toHaveBeenLastCalledWith(40);
  } finally {
    await screen.dispose();
  }
});

test("folds help into overflow when the column is tight", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome(), { helpVisible: false });
    expect(screen.items()).toEqual([
      "More options",
      "Disconnect",
      "Open display options",
      "divider",
      "Show keyboard",
    ]);
    expect(screen.button("Gestures and help")).toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("draws no Keyboard item in the capsule when it is absent", async () => {
  const screen = setup();
  try {
    await screen.mount(duoChrome(), { keyboard: null });
    expect(screen.items()).toEqual([
      "More options",
      "Disconnect",
      "Open display options",
      "Gestures and help",
    ]);
    expect(screen.footItems()).toEqual([]);
  } finally {
    await screen.dispose();
  }
});

test("the rail ends at the usable edge and the picture fills the rest", async () => {
  const cases = [
    {
      window: { width: 1200, height: 800 },
      hingeX: 600,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      rail: { x: 1144, y: 0, width: 56, height: 800 },
      edge: 1200,
    },
    {
      // No bar report yet: R = max(56, 44) is one flush band, so the design
      // column is the band itself (1350 - 56 = 1294), never 56 + right; the
      // bar's limits only move the targets inside it.
      window: { width: 1350, height: 900 },
      hingeX: 671,
      safeArea: { top: 32, bottom: 20, left: 0, right: 44 },
      rail: { x: 1294, y: 0, width: 56, height: 900 },
      edge: 1350,
    },
    {
      window: { width: 841, height: 673 },
      hingeX: 420,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      rail: { x: 785, y: 0, width: 56, height: 673 },
      edge: 841,
    },
  ];
  for (const entry of cases) {
    const chrome = duoChrome(entry);
    expect(chrome.duoRail).toEqual(entry.rail);
    // The panel's right side is the confirmed edge.
    expect(chrome.duoRail!.x + chrome.duoRail!.width).toBe(entry.edge);
    // The picture fills everything left of the rail, across the crease, and
    // runs right up to the panel's hairline.
    expect(chrome.content.x).toBe(entry.safeArea.left);
    expect(chrome.content.x + chrome.content.width).toBe(entry.rail.x);
    expect(overlaps(chrome.content, chrome.duoRail!)).toBe(false);
    const screen = setup();
    try {
      await screen.mount(chrome);
      expect(screen.rect()).toEqual(entry.rail);
      // The column is centred, not pushed by a right safe padding.
      expect(screen.padding().right).toBe(0);
      expect(chrome.duoRailItems!.x + chrome.duoRailItems!.width / 2).toBe(
        chrome.duoRail!.x + chrome.duoRail!.width / 2,
      );
    } finally {
      await screen.dispose();
    }
  }
});

test("a 36 pt right bar pulls the drawn targets and the menu slots onto the legal lane", async () => {
  const window = { width: 951, height: 669 };
  const safeArea = { top: 0, bottom: 34, left: 0, right: 84 };
  const chrome = duoChrome({
    window,
    safeArea,
    hingeX: 471,
    metrics: { ...window, safeArea, rightBarInsets: { top: 46, bottom: 34, left: 0, right: 36 } },
  });
  const layout = chrome.duoRailLayout!;
  // The band is 867..951 and the bar ends at 915, so the 48 pt hit lane
  // centers at 891: 18 pt left of the band axis, not outside the bar.
  expect(layout.axisX).toBe(909);
  expect(layout.first).toMatchObject({ x: 869, width: 44 });
  expect(layout.footer).toMatchObject({ x: 869, width: 44 });
  expect(layout.first.x + layout.first.width + 2).toBeLessThanOrEqual(window.width - 36);

  const slots = duoRailSlots(layout, { inputMode: true, help: true, keyboard: true });
  for (const slot of [
    slots.display,
    slots.inputMode!,
    slots.help!,
    slots.overflow,
    slots.keyboard!,
  ]) {
    expect(slot.x).toBe(layout.first.x);
  }

  const screen = setup();
  try {
    await screen.mount(chrome);
    const scroll = screen.surface().querySelector<HTMLElement>('[data-scroll="true"]')!;
    // Centering splits the 18 pt shift across both sides: 36 pt on the right.
    expect(scroll.getAttribute("data-padding-right")).toBe("36");
    expect(screen.surface().querySelector('[data-testid="mirror-rail-capsule"]')).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("a zero viewport mounts no interactive controls", async () => {
  // The safe top is below the safe floor: the resolver confirms no height and
  // no target interval.
  const chrome = duoChrome({
    window: { width: 951, height: 40 },
    safeArea: { top: 32, bottom: 20, left: 0, right: 84 },
    hingeX: 471,
  });
  expect(chrome.duoRailLayout!.viewport.height).toBe(0);
  expect(chrome.duoRailLayout!.first.height).toBe(0);
  const screen = setup();
  try {
    await screen.mount(chrome);
    // The edge panel still draws; its controls do not.
    expect(screen.surface()).toBeDefined();
    expect(screen.container.querySelector("button")).toBeNull();
    expect(screen.container.querySelector('[data-testid="mirror-rail-capsule"]')).toBeNull();
    expect(screen.container.querySelector('[data-testid="mirror-rail-bottom"]')).toBeNull();
  } finally {
    await screen.dispose();
  }
});
