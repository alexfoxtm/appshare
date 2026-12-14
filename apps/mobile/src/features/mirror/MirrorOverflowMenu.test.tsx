// @vitest-environment jsdom

/**
 * The `⋯` overflow tree: every root row with its current value, in-place
 * drill-down behind a back header, hardware Back popping one level before it
 * closes the dropdown, checkmarks following a pick, a disabled row refusing
 * presses, and no row drawn twice (and no row leading to an empty page).
 */

import { act, type ComponentProps, type CSSProperties, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

import type { HostSettings } from "../../../modules/appshare-mirror/src/index.ts";

const backHandlers = vi.hoisted(() => [] as Array<() => boolean>);

vi.mock("react-native", () => ({
  View: ({
    children,
    style,
    accessibilityRole,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    style?: Record<string, unknown>;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      style={style as CSSProperties | undefined}
    >
      {children}
    </div>
  ),
  ScrollView: ({ children, style }: { children?: ReactNode; style?: Record<string, unknown> }) => (
    <div data-scroll="" style={style as CSSProperties | undefined}>
      {children}
    </div>
  ),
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
  pendingBitrate: null,
  presets: [4_000_000, 15_000_000, 25_000_000],
};

/** Every prop the stage can pass, so each test can drop or override one. */
function fullProps(
  overrides: Partial<ComponentProps<typeof MirrorOverflowMenu>> = {},
): ComponentProps<typeof MirrorOverflowMenu> {
  return {
    rect: { x: 90, y: 56, width: 280, height: 440 },
    onClose: vi.fn(),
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
  return {
    async render(overrides: Partial<ComponentProps<typeof MirrorOverflowMenu>> = {}) {
      await act(async () => root.render(<MirrorOverflowMenu {...fullProps(overrides)} />));
    },
    rows() {
      return [...container.querySelectorAll<HTMLButtonElement>("button[aria-label]")];
    },
    labels() {
      return this.rows().map((row) => row.getAttribute("aria-label"));
    },
    row(label: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
    },
    /** The menu surface and its scrollable body. */
    menu() {
      return container.querySelector<HTMLElement>('[role="menu"]');
    },
    scroll() {
      return container.querySelector<HTMLElement>("[data-scroll]");
    },
    /** Rows showing a checkmark, by label. */
    checkmarked() {
      return this.rows()
        .filter((row) => row.querySelector('[data-icon="checkmark"]') !== null)
        .map((row) => row.getAttribute("aria-label"));
    },
    async press(label: string) {
      await act(async () => this.row(label)!.click());
    },
    async hardwareBack() {
      await act(async () => {
        backHandlers.at(-1)?.();
      });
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

it("draws every root row once, each with its current value and a chevron or checkmark", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.labels()).toEqual([
      "Display",
      "Input",
      "Scaling",
      "Quality",
      "Keys",
      "Spaces",
      "Split at fold",
      "Gestures & help",
    ]);
    expect(ui.row("Display")!.getAttribute("aria-valuetext")).toBe("Studio Display 2");
    expect(ui.row("Input")!.getAttribute("aria-valuetext")).toBe("Trackpad");
    expect(ui.row("Scaling")!.getAttribute("aria-valuetext")).toBe("Fit screen");
    expect(ui.row("Quality")!.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
    expect(ui.row("Keys")!.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")!.getAttribute("aria-valuetext")).toBe("2 / 4");
    expect(ui.row("Split at fold")!.getAttribute("aria-valuetext")).toBe("On");
    // Submenus disclose; direct toggles show their state instead.
    expect(ui.checkmarked()).toEqual(["Split at fold"]);
    for (const label of ["Display", "Input", "Scaling", "Quality", "Spaces", "Gestures & help"]) {
      expect(ui.row(label)!.querySelector('[data-icon="chevron.right"]')).not.toBeNull();
    }
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
  } finally {
    await ui.dispose();
  }
});

it("falls back to this device's frame rate for Quality when the Mac sends no settings", async () => {
  const ui = setup();
  try {
    await ui.render({
      quality: { settings: null, busy: false, disabled: false, note: null, onChange: vi.fn() },
      frameRate: { value: "auto", disabled: false, onChange: vi.fn() },
    });
    expect(ui.row("Quality")!.getAttribute("aria-valuetext")).toBe("Auto");
    await ui.render({
      quality: { settings: null, busy: false, disabled: false, note: null, onChange: vi.fn() },
      frameRate: { value: 30, disabled: false, onChange: vi.fn() },
    });
    expect(ui.row("Quality")!.getAttribute("aria-valuetext")).toBe("30 fps");
    // Nothing to show inside: no Quality entry at all.
    await ui.render({ quality: null, frameRate: null });
    expect(ui.row("Quality")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("drills into a submenu in place and Back pops exactly one level", async () => {
  const ui = setup();
  const onClose = vi.fn();
  try {
    await ui.render({ onClose });
    await ui.press("Input");
    // The same panel now holds the child page behind its back header.
    expect(ui.labels()).toEqual(["Back", "Direct Touch", "Trackpad"]);
    expect(ui.text()).toContain("Input");
    expect(ui.row("Display")).toBeNull();
    await ui.press("Back");
    expect(ui.row("Display")).not.toBeNull();

    // Hardware Back: one level per press, then the dropdown closes.
    await ui.press("Scaling");
    expect(ui.row("Fit screen")).not.toBeNull();
    await ui.hardwareBack();
    expect(ui.row("Display")).not.toBeNull();
    expect(onClose).not.toHaveBeenCalled();
    await ui.hardwareBack();
    expect(onClose).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});

it("opens the Display picker as the Display submenu without closing the overflow", async () => {
  const ui = setup();
  const onClose = vi.fn();
  const onOpen = vi.fn();
  try {
    await ui.render({ onClose, display: { name: "Studio Display 2", onOpen } });
    await ui.press("Display");
    expect(onOpen).toHaveBeenCalledOnce();
    // The picker is the child menu: its Back returns to this root, so the
    // overflow must stay open underneath it.
    expect(onClose).not.toHaveBeenCalled();
    expect(ui.row("Quality")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("scrolls the menu body so every row stays reachable under the pinned back header", async () => {
  const ui = setup();
  try {
    await ui.render();
    // The surface stays anchored and bounded by the stage's rect…
    expect(ui.menu()!.style.maxHeight).toBe("440px");
    // …and the rows live in a body that can shrink and scroll inside it.
    const body = ui.scroll()!;
    expect(body.style.flexShrink).toBe("1");
    for (const row of ui.rows()) expect(body.contains(row)).toBe(true);

    // The longest page keeps its last frame-rate row in the scrollable body…
    await ui.press("Quality");
    expect(body.contains(ui.row("120 fps")!)).toBe(true);
    expect(body.contains(ui.row("Auto")!)).toBe(true);
    // …while the back header stays pinned outside it.
    expect(body.contains(ui.row("Back")!)).toBe(false);
  } finally {
    await ui.dispose();
  }
});

it("moves the checkmark when a submenu pick changes", async () => {
  const ui = setup();
  const onChange = vi.fn();
  try {
    await ui.render({ frameRate: { value: 60, disabled: false, onChange } });
    await ui.press("Quality");
    expect(ui.checkmarked()).toContain("60 fps");
    expect(ui.checkmarked()).not.toContain("120 fps");
    await ui.press("120 fps");
    expect(onChange).toHaveBeenCalledExactlyOnceWith(120);
    // The Mac confirms: the shown state follows the new value.
    await ui.render({ frameRate: { value: 120, disabled: false, onChange } });
    expect(ui.checkmarked()).toContain("120 fps");
    expect(ui.checkmarked()).not.toContain("60 fps");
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
      ["Input", ["Back", "Direct Touch", "Trackpad"], "Direct Touch"],
      ["Scaling", ["Back", "Fit screen", "Fill screen", "Reset zoom"], "Fill screen"],
      ["Spaces", ["Back"], "Space rows"],
    ] as const) {
      await ui.press(page);
      expect(ui.labels()).toEqual([...rows]);
      expect(new Set(ui.labels()).size).toBe(ui.labels().length);
      expect(ui.text()).toContain(shown);
      await ui.press("Back");
    }
    await ui.press("Quality");
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
    for (const label of ["Auto", "30 fps", "60 fps", "120 fps"]) {
      expect(ui.labels().filter((row) => row === label)).toHaveLength(1);
    }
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
    expect(ui.labels()).toEqual(["Display", "Scaling"]);
    await ui.render({ spaces: { value: "2 / 4", row: null } });
    expect(ui.row("Spaces")).toBeNull();
    await ui.render({
      quality: {
        settings: { supported: false },
        busy: false,
        disabled: false,
        note: null,
        onChange: vi.fn(),
      },
      frameRate: null,
    });
    expect(ui.row("Quality")).toBeNull();
    // A frame rate alone still gets its entry, and the page holds only it.
    await ui.render({
      quality: {
        settings: { supported: false },
        busy: false,
        disabled: false,
        note: null,
        onChange: vi.fn(),
      },
      frameRate: { value: 30, disabled: true, onChange: vi.fn() },
    });
    await ui.press("Quality");
    expect(ui.labels()).toEqual(["Back", "Auto", "30 fps", "60 fps", "120 fps"]);
    expect(ui.row("30 fps")!.disabled).toBe(true);
    expect(ui.text()).toContain("Screen shares only.");
  } finally {
    await ui.dispose();
  }
});
