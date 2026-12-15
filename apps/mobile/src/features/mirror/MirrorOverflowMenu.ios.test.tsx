/**
 * The iOS overflow menu: the Neon §4 tree with current values, one nested
 * submenu, native checkmarks, and the anchored (never centered-modal)
 * iOS presentation of the shared RN menu component.
 */

// @vitest-environment jsdom

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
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
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    accessibilityValue,
    accessibilityHint,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
    accessibilityValue?: { text?: string };
    accessibilityHint?: string;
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
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string; android: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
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
    display: { name: "Display 1", onOpen: noop },
    input: { mode: "touchpad", enabled: true, onChange: noop },
    scaling: {
      mode: "fit",
      fitLabel: "Fit",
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
      const close = this.container.querySelector<HTMLButtonElement>('button[aria-label="Close"]')!;
      await act(async () => close.click());
      await render(last);
    },
    menu: () => container.querySelector('[role="menu"]') as HTMLElement | null,
    rows: () => [...container.querySelectorAll('button[role="menuitem"]')] as HTMLButtonElement[],
    row: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[role="menuitem"][aria-label="${label}"]`),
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

it("renders the Neon §4 tree with the current value as each row's trailing subtitle", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.row("Display")?.getAttribute("aria-valuetext")).toBe("Display 1");
    expect(ui.row("Quality")?.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
    expect(ui.row("Scaling")?.getAttribute("aria-valuetext")).toBe("Fit");
    expect(ui.row("Keys")?.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")?.getAttribute("aria-valuetext")).toBe("1 / 2");
    expect(ui.row("Split at fold")?.getAttribute("aria-valuetext")).toBe("On");
    expect(ui.rows().map((row) => row.getAttribute("aria-label"))).toEqual([
      "Display",
      "Quality",
      "Scaling",
      "Keys",
      "Spaces",
      "Split at fold",
      "Help",
    ]);
    // Only rows that swap the panel for a submenu hint at it. Display and
    // Help close the menu and open their own surfaces instead.
    expect(ui.row("Display")?.getAttribute("aria-description")).toBeNull();
    expect(ui.row("Quality")?.getAttribute("aria-description")).toBe("Opens submenu");
    expect(ui.row("Scaling")?.getAttribute("aria-description")).toBe("Opens submenu");
    expect(ui.row("Spaces")?.getAttribute("aria-description")).toBe("Opens submenu");
    expect(ui.row("Help")?.getAttribute("aria-description")).toBeNull();
    // Input and Frame rate are set in the menu itself, no submenu.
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
    await act(async () => ui.choice("Input")!.segment("Direct Touch").click());
    expect(onInput).toHaveBeenCalledExactlyOnceWith("directTouch");
    await act(async () => ui.choice("Frame rate")!.segment("60 fps").click());
    expect(onRate).not.toHaveBeenCalled();
    await act(async () => ui.choice("Frame rate")!.segment("Auto").click());
    expect(onRate).toHaveBeenCalledExactlyOnceWith("auto");
    // Disabled: the segments ignore taps and the note says why.
    await ui.render({
      input: { mode: "touchpad", enabled: false, onChange: onInput },
      frameRate: { value: 30, disabled: true, onChange: onRate },
    });
    ui.choice("Input")!.segment("Direct Touch").click();
    ui.choice("Frame rate")!.segment("120 fps").click();
    expect(onInput).toHaveBeenCalledOnce();
    expect(onRate).toHaveBeenCalledOnce();
    expect(ui.container.textContent).toContain("Screen shares only.");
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
    // Frame rate moved to the root, so the Quality page holds none of it.
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.row("120 fps")).toBeNull();
    // The resolution presets arrive with the Mac's current selection.
    const balanced = ui.container.querySelector('button[aria-label="Balanced, 15 Mbps"]');
    expect(balanced).not.toBeNull();
    // Back pops to the root tree.
    const back = ui.container.querySelector('button[aria-label="Back"]');
    expect(back).not.toBeNull();
    await ui.press("Back");
    expect(ui.row("Display")).not.toBeNull();
    expect(ui.choice("Frame rate")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("marks direct toggles and submenu picks with the native checkmark state", async () => {
  const ui = setup();
  try {
    const onToggle = vi.fn();
    await ui.render({ keys: { open: true, available: true, onToggle } });
    // A direct toggle reads checked and fires its toggle.
    expect(ui.row("Keys")?.getAttribute("aria-checked")).toBe("true");
    expect(ui.row("Split at fold")?.getAttribute("aria-checked")).toBe("true");
    await act(async () => ui.row("Keys")!.click());
    expect(onToggle).toHaveBeenCalledTimes(1);
    // A nested submenu marks the active option.
    await ui.press("Scaling");
    expect(ui.row("Fit")?.getAttribute("aria-checked")).toBe("true");
    expect(ui.row("Fill screen")?.getAttribute("aria-checked")).toBe("false");
    expect(ui.row("Fit")?.querySelector('[data-symbol="checkmark"]')).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("closes after a Scaling pick", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  try {
    await ui.render({
      scaling: {
        mode: "fit",
        fitLabel: "Fit screen",
        fillDisabled: false,
        enabled: true,
        onSelect,
      },
    });
    await ui.press("Scaling");
    await ui.press("Fill screen");
    expect(onSelect).toHaveBeenCalledExactlyOnceWith("fill");
    expect(ui.open()).toBe(false);
    expect(ui.menu()).toBeNull();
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
    await ui.press("Scaling");
    expect(ui.row("Display")).toBeNull();
    await ui.escape();
    // …popping the open submenu before it closes anything…
    expect(ui.open()).toBe(true);
    expect(ui.row("Display")).not.toBeNull();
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
