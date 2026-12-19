/**
 * The iOS overflow menu: the Neon §4 tree with current values, one nested submenu, native
 * checkmarks, and the anchored (never centered-modal) iOS presentation of the shared RN menu
 * component.
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";
// The shared chrome follows the Material roles on Android and the fixed
// platter pairs on iOS.
const pickedFill = isAndroid ? "bg-secondary" : "bg-white/[0.16]";
const pickedLabel = isAndroid ? "text-secondary-foreground" : "text-white";
const offLabel = isAndroid ? "text-foreground" : "text-[#BFC1C7]";
const bodyText = isAndroid ? "text-foreground-muted" : "text-[#BFC1C7]";
const bodyTint = isAndroid ? "accent-foreground-muted" : "accent-[#BFC1C7]";
const titleText = isAndroid ? "text-foreground" : "text-[#F5F5F5]";

vi.mock("react-native", () => ({
  View: ({
    children,
    style,
    testID,
    accessibilityRole,
    accessibilityLabel,
    accessibilityViewIsModal,
    onAccessibilityEscape,
  }: {
    children?: ReactNode;
    style?: Record<string, number | string>;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityViewIsModal?: boolean;
    onAccessibilityEscape?: () => void;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-modal={accessibilityViewIsModal ? "true" : undefined}
      data-testid={testID}
      style={style as React.CSSProperties}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  Switch: (props: {
    value?: boolean;
    onValueChange?: (value: boolean) => void;
    accessibilityLabel?: string;
  }) => (
    <button
      role="switch"
      aria-checked={props.value}
      aria-label={props.accessibilityLabel}
      onClick={() => props.onValueChange?.(!props.value)}
    />
  ),
  Animated: { createAnimatedComponent: <T,>(component: T) => component },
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
    accessibilityState?: { checked?: boolean; disabled?: boolean };
    accessibilityValue?: { text?: string };
    accessibilityHint?: string;
    className?: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-valuetext={accessibilityValue?.text}
      aria-description={accessibilityHint}
      data-class={className}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
  ActivityIndicator: ({ accessibilityLabel }: { accessibilityLabel?: string }) => (
    <div role="progressbar" aria-label={accessibilityLabel} />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children, className }: { children: ReactNode; className?: string }) => (
    <span data-class={className}>{children}</span>
  ),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    tintColorClassName,
  }: {
    name: string | { ios: string; android: string };
    tintColorClassName?: string;
  }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} data-tint={tintColorClassName} />
  ),
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    children,
    accessibilityLabel,
    accessibilityState,
    disabled,
    onPress,
  }: {
    children: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));

import { MirrorOverflowMenu } from "./MirrorOverflowMenu.ios";

const settings: HostSettings = {
  supported: true,
  bitrate: 15_000_000,
  maxFPS: 60,
  captureScale: 2,
  stream: { width: 1512, height: 982, fps: 60, mbps: 15 },
  away: null,
  pinnedBitrate: null,
  pinnedMaxFPS: null,
  pinnedCaptureScale: null,
  pendingBitrate: null,
  pendingMaxFPS: null,
  pendingCaptureScale: null,
  presets: [4_000_000, 15_000_000, 25_000_000],
  maxFPSChoices: [30, 60],
  captureScaleChoices: [1, 2],
};

type MenuProps = ComponentProps<typeof MirrorOverflowMenu>;

function baseProps(extra: Partial<MenuProps> = {}): MenuProps {
  const noop = () => {};
  return {
    rect: { x: 98, y: 120, width: 280, height: 440 },
    page: "root",
    onPage: noop,
    onClose: noop,
    onEscape: noop,
    input: { mode: "touchpad", enabled: true, onChange: noop },
    scaling: {
      mode: "fit",
      scale: 1,
      fitLabel: "Fit screen",
      fillDisabled: false,
      enabled: true,
      onSelect: noop,
    },
    quality: { settings, busy: false, disabled: false, note: null, onChange: noop },
    frameRate: { value: 60, disabled: false, onChange: noop },
    keys: { open: false, available: true, onToggle: noop },
    spaces: { value: "1 / 2", row: <div>Spaces stub</div> },
    split: { value: true, onChange: noop },
    help: noop,
    ...extra,
  };
}

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  // The stage owns the open menu and its page, so the harness does too: the
  // callbacks below update real state and every interaction re-renders from
  // it, exactly as MirrorStage does. A dismissal must take the panel away,
  // not just fire a mock.
  let open = true;
  let page: MenuProps["page"] = "root";
  let last: Partial<MenuProps> = {};
  const render = async (props: Partial<MenuProps> = {}) => {
    last = props;
    await act(async () =>
      root.render(
        open ? (
          <MirrorOverflowMenu
            {...baseProps({
              page,
              ...props,
              onPage: (next) => {
                page = next;
              },
              onClose: () => {
                open = false;
              },
              onEscape: () => {
                if (page !== "root") page = "root";
                else open = false;
              },
            })}
          />
        ) : null,
      ),
    );
  };
  return {
    container,
    render,
    open: () => open,
    /** Reopens the menu on the root page, as a fresh press on the trigger would. */
    async reopen() {
      open = true;
      page = "root";
      await render(last);
    },
    /** The VoiceOver escape gesture on the panel; the stage decides its effect. */
    async escape() {
      const menu = this.menu()!;
      await act(async () => {
        menu.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
      });
      await render(last);
    },
    /** The header's labeled Close, for readers who cannot perform the gesture. */
    async close() {
      const close = this.container.querySelector<HTMLButtonElement>('button[aria-label="Done"]')!;
      await act(async () => close.click());
      await render(last);
    },
    menu: () => container.querySelector('[role="menu"]') as HTMLElement | null,
    rows: () => [...container.querySelectorAll('button[role="menuitem"]')] as HTMLButtonElement[],
    row: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[role="menuitem"][aria-label="${label}"]`),
    text: (copy: string) =>
      [...container.querySelectorAll("span")].find(
        (span) => span.textContent === copy && span.getAttribute("data-class") !== null,
      ),
    async press(label: string) {
      const target =
        this.row(label) ??
        this.container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
      await act(async () => target!.click());
      await render(last);
    },
    /** An inline choice row's segment labels and its picked one. */
    choice: (title: string) => {
      const group = container.querySelector(`[role="radiogroup"][aria-label="${title}"]`);
      if (group === null) return null;
      const segments = [...group.querySelectorAll<HTMLButtonElement>('button[role="radio"]')];
      return {
        labels: segments.map((segment) => segment.getAttribute("aria-label")),
        picked: segments
          .filter((segment) => segment.getAttribute("aria-checked") === "true")
          .map((segment) => segment.getAttribute("aria-label")),
        segment: (label: string) => segments.find((s) => s.getAttribute("aria-label") === label)!,
      };
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("shows current values in the root menu and identifies the submenus", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.row("Quality")?.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
    expect(ui.row("Keys")?.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")?.getAttribute("aria-valuetext")).toBe("1 / 2");
    expect(ui.row("Split at fold")?.getAttribute("aria-valuetext")).toBe("On");
    expect(ui.rows().map((row) => row.getAttribute("aria-label"))).toEqual([
      "Spaces",
      "Keys",
      "Gestures & help",
      "Split at fold",
      "Quality",
    ]);
    // Only rows that swap the panel for a submenu hint at it. Help opens a separate surface.
    expect(ui.row("Quality")?.getAttribute("aria-description")).toBe("Opens submenu");
    expect(ui.row("Spaces")?.getAttribute("aria-description")).toBe("Opens submenu");
    expect(ui.row("Gestures & help")?.getAttribute("aria-description")).toBeNull();
    expect(ui.choice("Scaling")).toMatchObject({
      labels: ["Fit screen", "Fill screen"],
      picked: ["Fit screen"],
    });
    expect(ui.row("Input")).toBeNull();
    expect(ui.choice("Input")).toMatchObject({
      labels: ["Direct Touch", "Trackpad"],
      picked: ["Trackpad"],
    });
    expect(ui.choice("Frame rate")).toMatchObject({
      labels: ["Auto", "30 fps", "60 fps", "120 fps"],
      picked: ["60 fps"],
    });
  } finally {
    await ui.dispose();
  }
});

it("switches Input and Frame rate in one tap and ignores a tap on the current pick", async () => {
  const ui = setup();
  const onInput = vi.fn();
  const onRate = vi.fn();
  try {
    await ui.render({
      input: { mode: "touchpad", enabled: true, onChange: onInput },
      frameRate: { value: 60, disabled: false, onChange: onRate },
    });
    // The selected segment is a tonal fill with its own label pair; the
    // others use the body pair.
    const picked = ui.choice("Frame rate")!.segment("60 fps");
    expect(picked.getAttribute("data-class")).toContain(pickedFill);
    expect(
      [...picked.querySelectorAll("span")]
        .find((span) => span.textContent === "60 fps")!
        .getAttribute("data-class"),
    ).toContain(pickedLabel);
    expect(
      [...ui.choice("Frame rate")!.segment("Auto").querySelectorAll("span")]
        .find((span) => span.textContent === "Auto")!
        .getAttribute("data-class"),
    ).toContain(offLabel);
    await act(async () => ui.choice("Input")!.segment("Direct Touch").click());
    expect(onInput).toHaveBeenCalledExactlyOnceWith("directTouch");
    await act(async () => ui.choice("Frame rate")!.segment("60 fps").click());
    expect(onRate).not.toHaveBeenCalled();
    await act(async () => ui.choice("Frame rate")!.segment("Auto").click());
    expect(onRate).toHaveBeenCalledExactlyOnceWith("auto");
    // Disabled: the Input segments ignore taps, and the device frame rate
    // that a window share cannot use is not drawn at all.
    await ui.render({
      input: { mode: "touchpad", enabled: false, onChange: onInput },
      frameRate: { value: 30, disabled: true, onChange: onRate },
    });
    ui.choice("Input")!.segment("Direct Touch").click();
    expect(ui.choice("Frame rate")).toBeNull();
    expect(onInput).toHaveBeenCalledOnce();
    expect(onRate).toHaveBeenCalledOnce();
    expect(ui.container.textContent).not.toContain("Screen shares only.");
  } finally {
    await ui.dispose();
  }
});

it("drills into the Quality submenu (Resolution only) and back", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.press("Quality");
    expect(ui.container.textContent).toContain("Resolution");
    // The bare caption rides the menu platter in the body pair.
    expect(ui.text("Resolution")?.getAttribute("data-class")).toContain(bodyText);
    // Frame rate moved to the root, so the Quality page holds none of it.
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.row("120 fps")).toBeNull();
    // The resolution presets arrive with the Mac's current selection.
    const balanced = ui.container.querySelector('button[aria-label="Balanced, 15 Mbps"]');
    expect(balanced).not.toBeNull();
    // Back pops to the root tree; its header title and chevron are fixed pairs.
    const back = ui.container.querySelector('button[aria-label="Back"]');
    expect(back).not.toBeNull();
    expect(back!.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(bodyTint);
    expect(ui.text("Quality")?.getAttribute("data-class")).toContain(titleText);
    await ui.press("Back");
    expect(ui.choice("Scaling")).not.toBeNull();
    expect(ui.choice("Frame rate")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("marks direct toggles with the native checkmark state", async () => {
  const ui = setup();
  try {
    const onToggle = vi.fn();
    await ui.render({ keys: { open: true, available: true, onToggle } });
    // A direct toggle reads checked and fires its toggle.
    expect(ui.row("Keys")?.getAttribute("aria-checked")).toBe("true");
    expect(ui.row("Split at fold")?.getAttribute("aria-checked")).toBe("true");
    await act(async () => ui.row("Keys")!.click());
    expect(onToggle).toHaveBeenCalledTimes(1);
    expect(ui.row("Keys")?.querySelector('[data-symbol="checkmark"]')).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("keeps Scaling on the root after a pick and ignores the selected segment", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  try {
    const scaling = { ...baseProps().scaling, onSelect };
    await ui.render({ scaling });
    await ui.press("Fill screen");
    expect(onSelect).toHaveBeenCalledExactlyOnceWith("fill");
    await ui.render({ scaling: { ...scaling, mode: "fill" } });
    expect(ui.choice("Scaling")!.picked).toEqual(["Fill screen"]);
    await ui.press("Fill screen");
    expect(onSelect).toHaveBeenCalledOnce();
    await ui.press("Fit screen");
    expect(onSelect).toHaveBeenLastCalledWith("fit");
    // A pick is not a dismissal: the menu stays open on its root page.
    expect(ui.open()).toBe(true);
  } finally {
    await ui.dispose();
  }
});

it("presents the menu as an anchored panel, never a centered modal", async () => {
  const ui = setup();
  try {
    await ui.render();
    const menu = ui.menu();
    expect(menu).not.toBeNull();
    // Anchored to the trigger rect: absolute, at the given origin and width.
    expect(menu!.style.position).toBe("absolute");
    expect(menu!.style.left).toBe("98px");
    expect(menu!.style.top).toBe("120px");
    expect(menu!.style.width).toBe("280px");
    // No centered-modal surface: no dialog role, no full-screen scrim style.
    expect(ui.container.querySelector('[role="dialog"]')).toBeNull();
    expect(menu!.style.transform).toBe("");
  } finally {
    await ui.dispose();
  }
});

it("dismisses the root menu with the escape gesture or the labeled Close", async () => {
  const ui = setup();
  try {
    await ui.render();
    // A modal panel must answer VoiceOver's escape gesture…
    expect(ui.menu()!.getAttribute("aria-modal")).toBe("true");
    await ui.press("Spaces");
    expect(ui.row("Spaces")).toBeNull();
    await ui.escape();
    // …popping the open submenu before it closes anything…
    expect(ui.open()).toBe(true);
    expect(ui.row("Spaces")).not.toBeNull();
    await ui.escape();
    // …and dismissing the panel at the root.
    expect(ui.open()).toBe(false);
    expect(ui.menu()).toBeNull();
    // …and keep a labeled close button for readers who cannot perform it.
    await ui.reopen();
    await ui.close();
    expect(ui.open()).toBe(false);
    expect(ui.menu()).toBeNull();
  } finally {
    await ui.dispose();
  }
});
