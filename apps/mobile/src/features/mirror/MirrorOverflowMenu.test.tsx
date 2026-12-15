// @vitest-environment jsdom

/**
 * The `⋯` overflow tree: every root row with its current value, in-place
 * drill-down behind a back header, hardware Back popping one level before it
 * closes the dropdown, checkmarks following a pick, a disabled row refusing
 * presses, and no row drawn twice (and no row leading to an empty page).
 */

import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

const backHandlers = vi.hoisted(() => [] as Array<() => boolean>);

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("react-native", () => ({
  Platform: { OS: "ios", select: (options: { ios?: unknown }) => options.ios },
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityViewIsModal,
    onAccessibilityEscape,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityViewIsModal?: boolean;
    onAccessibilityEscape?: () => void;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-modal={accessibilityViewIsModal ? "true" : undefined}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ActivityIndicator: () => null,
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    accessibilityValue,
    disabled,
    onPress,
  }: {
    children?: ReactNode | (() => ReactNode);
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
    accessibilityValue?: { text?: string };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-valuetext={accessibilityValue?.text}
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      disabled={disabled}
      onClick={onPress}
    >
      {typeof children === "function" ? children() : children}
    </button>
  ),
  BackHandler: {
    addEventListener: (_event: string, handler: () => boolean) => {
      backHandlers.push(handler);
      return {
        remove: () => {
          const index = backHandlers.indexOf(handler);
          if (index >= 0) backHandlers.splice(index, 1);
        },
      };
    },
  },
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    accessibilityRole,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
  }) => <span role={accessibilityRole}>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string } }) => (
    <span data-icon={typeof name === "string" ? name : name.ios} />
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
    children?: ReactNode;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; disabled?: boolean };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-selected={accessibilityState?.selected}
      disabled={disabled}
      onClick={onPress}
    >
      {children}
    </button>
  ),
}));

import { MirrorOverflowMenu } from "./MirrorOverflowMenu";

/** The Mac's kind 16 settings as the Quality section reads them. */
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

/** Every prop the stage can pass, so each test can drop or override one. */
function fullProps(
  overrides: Partial<ComponentProps<typeof MirrorOverflowMenu>> = {},
): ComponentProps<typeof MirrorOverflowMenu> {
  return {
    rect: { x: 90, y: 56, width: 280, height: 440 },
    page: "root",
    onPage: vi.fn(),
    onClose: vi.fn(),
    onEscape: vi.fn(),
    display: { name: "Studio Display 2", onOpen: vi.fn() },
    input: { mode: "touchpad", enabled: true, onChange: vi.fn() },
    scaling: {
      mode: "fit",
      fitLabel: "Fit screen",
      fillDisabled: false,
      enabled: true,
      onSelect: vi.fn(),
      onReset: vi.fn(),
    },
    quality: { settings, busy: false, disabled: false, note: null, onChange: vi.fn() },
    frameRate: { value: 60, disabled: false, onChange: vi.fn() },
    keys: { open: false, available: true, onToggle: vi.fn() },
    spaces: { value: "2 / 4", row: <span>Space rows</span> },
    split: { value: true, onChange: vi.fn() },
    help: vi.fn(),
    ...overrides,
  };
}

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  // The stage owns the open menu and its page, so the harness does too: the
  // callbacks below update real state and every interaction re-renders from
  // it, exactly as MirrorStage does. A dismissal must take the panel away,
  // not just fire a mock.
  let open = true;
  let page: ComponentProps<typeof MirrorOverflowMenu>["page"] = "root";
  let last: Partial<ComponentProps<typeof MirrorOverflowMenu>> = {};
  const render = async (overrides: Partial<ComponentProps<typeof MirrorOverflowMenu>> = {}) => {
    last = overrides;
    await act(async () =>
      root.render(
        open ? (
          <MirrorOverflowMenu
            {...fullProps({
              page,
              ...overrides,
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
      const menu = container.querySelector('[role="menu"]')!;
      await act(async () => {
        menu.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
      });
      await render(last);
    },
    /** The header's labeled Close, for readers who cannot perform the gesture. */
    async close() {
      await act(async () => this.row("Close")!.click());
      await render(last);
    },
    rows() {
      return [
        ...container.querySelectorAll<HTMLButtonElement>('button[aria-label]:not([role="radio"])'),
      ];
    },
    /** The segments of an inline choice row, by label, with the picked one. */
    choice(title: string) {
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
    labels() {
      return this.rows().map((row) => row.getAttribute("aria-label"));
    },
    row(label: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
    },
    /** Rows showing a checkmark, by label. */
    checkmarked() {
      return this.rows()
        .filter((row) => row.querySelector('[data-icon="checkmark"]') !== null)
        .map((row) => row.getAttribute("aria-label"));
    },
    async press(label: string) {
      await act(async () => this.row(label)!.click());
      // The stage echoes the new page back down as a prop.
      await render(last);
    },
    text() {
      return container.textContent ?? "";
    },
    async dispose() {
      await act(async () => root.unmount());
      backHandlers.length = 0;
      vi.unstubAllGlobals();
    },
  };
}

it("draws every root row once, with Input and Frame rate set in place", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.labels()).toEqual([
      "Close",
      "Display",
      "Scaling",
      "Quality",
      "Keys",
      "Spaces",
      "Split at fold",
      "Gestures & help",
    ]);
    expect(ui.row("Display")!.getAttribute("aria-valuetext")).toBe("Studio Display 2");
    expect(ui.row("Scaling")!.getAttribute("aria-valuetext")).toBe("Fit screen");
    expect(ui.row("Quality")!.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
    expect(ui.row("Keys")!.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")!.getAttribute("aria-valuetext")).toBe("2 / 4");
    expect(ui.row("Split at fold")!.getAttribute("aria-valuetext")).toBe("On");
    // Two-way and four-way choices sit in the menu itself, no submenu.
    expect(ui.choice("Input")).toMatchObject({
      labels: ["Direct Touch", "Trackpad"],
      picked: ["Trackpad"],
    });
    expect(ui.choice("Frame rate")).toMatchObject({
      labels: ["Auto", "30 fps", "60 fps", "120 fps"],
      picked: ["60 fps"],
    });
    // Submenus disclose; direct toggles show their state instead.
    expect(ui.checkmarked()).toEqual(["Split at fold"]);
    for (const label of ["Display", "Scaling", "Quality", "Spaces", "Gestures & help"]) {
      expect(ui.row(label)!.querySelector('[data-icon="chevron.right"]')).not.toBeNull();
    }
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
  } finally {
    await ui.dispose();
  }
});

it("switches Input and Frame rate in one press and ignores a press on the current pick", async () => {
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
    await act(async () => ui.choice("Input")!.segment("Trackpad").click());
    expect(onInput).toHaveBeenCalledOnce();
    await act(async () => ui.choice("Frame rate")!.segment("120 fps").click());
    expect(onRate).toHaveBeenCalledExactlyOnceWith(120);
    // The Mac confirms: the shown pick follows the new value.
    await ui.render({ frameRate: { value: 120, disabled: false, onChange: onRate } });
    expect(ui.choice("Frame rate")!.picked).toEqual(["120 fps"]);
    // Still on the root: nothing drilled in.
    expect(ui.row("Display")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("disables an inline choice that cannot act and says why for frame rate", async () => {
  const ui = setup();
  const onInput = vi.fn();
  const onRate = vi.fn();
  try {
    await ui.render({
      input: { mode: "directTouch", enabled: false, onChange: onInput },
      frameRate: { value: 30, disabled: true, onChange: onRate },
    });
    const trackpad = ui.choice("Input")!.segment("Trackpad");
    expect(trackpad.disabled).toBe(true);
    expect(trackpad.getAttribute("aria-disabled")).toBe("true");
    trackpad.click();
    expect(onInput).not.toHaveBeenCalled();
    ui.choice("Frame rate")!.segment("Auto").click();
    expect(onRate).not.toHaveBeenCalled();
    expect(ui.text()).toContain("Screen shares only.");
  } finally {
    await ui.dispose();
  }
});

it("drills into a submenu in place and Back pops exactly one level", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.press("Scaling");
    // The same panel now holds the child page behind its back header.
    expect(ui.labels()).toEqual(["Back", "Close", "Fit screen", "Fill screen", "Reset zoom"]);
    expect(ui.row("Display")).toBeNull();
    expect(ui.choice("Input")).toBeNull();
    await ui.press("Back");
    expect(ui.row("Display")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("leaves the menu without a pick: the labeled Close and the escape gesture", async () => {
  const ui = setup();
  try {
    await ui.render();
    const menu = ui.container.querySelector('[role="menu"]')!;
    // The panel is modal, so it must answer the reader's escape gesture…
    expect(menu.getAttribute("aria-modal")).toBe("true");
    await ui.press("Scaling");
    expect(ui.row("Display")).toBeNull();
    await ui.escape();
    // …popping the open submenu before it closes anything…
    expect(ui.open()).toBe(true);
    expect(ui.row("Display")).not.toBeNull();
    await ui.escape();
    // …and dismissing the panel at the root.
    expect(ui.open()).toBe(false);
    expect(ui.container.querySelector('[role="menu"]')).toBeNull();
    // The header keeps a labeled close for readers who cannot perform it.
    await ui.reopen();
    await ui.close();
    expect(ui.open()).toBe(false);
    expect(ui.container.querySelector('[role="menu"]')).toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("disables a row that cannot act and ignores its press", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  try {
    await ui.render({
      scaling: {
        mode: "fit",
        fitLabel: "Fit screen",
        fillDisabled: true,
        enabled: true,
        onSelect,
      },
      keys: { open: false, available: false, onToggle: vi.fn() },
    });
    await ui.press("Scaling");
    const fill = ui.row("Fill screen")!;
    expect(fill.disabled).toBe(true);
    expect(fill.getAttribute("aria-disabled")).toBe("true");
    expect(fill.getAttribute("aria-checked")).toBe("false");
    fill.click();
    expect(onSelect).not.toHaveBeenCalled();
    await ui.press("Back");
    expect(ui.row("Keys")!.disabled).toBe(true);
    expect(ui.row("Keys")!.getAttribute("aria-valuetext")).toBe("Off");
  } finally {
    await ui.dispose();
  }
});

it("draws no row twice on any page and no entry to an empty page", async () => {
  const ui = setup();
  try {
    await ui.render();
    for (const [page, rows, shown] of [
      ["Scaling", ["Back", "Close", "Fit screen", "Fill screen", "Reset zoom"], "Fill screen"],
      ["Spaces", ["Back", "Close"], "Space rows"],
    ] as const) {
      await ui.press(page);
      expect(ui.labels()).toEqual([...rows]);
      expect(new Set(ui.labels()).size).toBe(ui.labels().length);
      expect(ui.text()).toContain(shown);
      await ui.press("Back");
    }
    // Quality holds resolution only; frame rate lives on the root.
    await ui.press("Quality");
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.text()).not.toContain("120 fps");
    await ui.press("Back");

    // Optional rows stay away when their page would be empty.
    await ui.render({
      input: undefined,
      quality: null,
      frameRate: null,
      keys: null,
      spaces: null,
      split: null,
      help: null,
    });
    expect(ui.labels()).toEqual(["Close", "Display", "Scaling"]);
    expect(ui.choice("Input")).toBeNull();
    expect(ui.choice("Frame rate")).toBeNull();
    await ui.render({ spaces: { value: "2 / 4", row: null } });
    expect(ui.row("Spaces")).toBeNull();
    // No Mac settings: no Quality entry, and frame rate still sits on the root.
    await ui.render({
      quality: {
        settings: { supported: false },
        busy: false,
        disabled: false,
        note: null,
        onChange: vi.fn(),
      },
      frameRate: { value: 30, disabled: false, onChange: vi.fn() },
    });
    expect(ui.row("Quality")).toBeNull();
    expect(ui.choice("Frame rate")!.picked).toEqual(["30 fps"]);
  } finally {
    await ui.dispose();
  }
});
