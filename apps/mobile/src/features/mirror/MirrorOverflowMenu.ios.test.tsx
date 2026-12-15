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
  }: {
    children?: ReactNode;
    style?: Record<string, number | string>;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      data-testid={testID}
      style={style as React.CSSProperties}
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
    disabled,
    onPress,
  }: {
    children?: ReactNode;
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
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-valuetext={accessibilityValue?.text}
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
    onClose: noop,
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
  return {
    container,
    async render(props: Partial<MenuProps> = {}) {
      await act(async () => root.render(<MirrorOverflowMenu {...baseProps(props)} />));
    },
    menu: () => container.querySelector('[role="menu"]') as HTMLElement | null,
    rows: () => [...container.querySelectorAll('button[role="menuitem"]')] as HTMLButtonElement[],
    row: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[role="menuitem"][aria-label="${label}"]`),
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
    expect(ui.row("Input")?.getAttribute("aria-valuetext")).toBe("Trackpad");
    expect(ui.row("Keys")?.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")?.getAttribute("aria-valuetext")).toBe("1 / 2");
    expect(ui.row("Split at fold")?.getAttribute("aria-valuetext")).toBe("On");
    expect(ui.rows().map((row) => row.getAttribute("aria-label"))).toEqual([
      "Display",
      "Quality",
      "Scaling",
      "Input",
      "Keys",
      "Spaces",
      "Split at fold",
      "Help",
    ]);
  } finally {
    await ui.dispose();
  }
});

it("drills into the nested Quality submenu (Resolution + Frame rate) and back", async () => {
  const ui = setup();
  try {
    await ui.render();
    await act(async () => ui.row("Quality")!.click());
    // The Quality page names both sections and the frame-rate options.
    expect(ui.container.textContent).toContain("Resolution");
    expect(ui.container.textContent).toContain("Frame rate");
    expect(ui.row("Auto")).not.toBeNull();
    expect(ui.row("120 fps")).not.toBeNull();
    // The resolution presets arrive with the Mac's current selection.
    const balanced = ui.container.querySelector('button[aria-label="Balanced, 15 Mbps"]');
    expect(balanced).not.toBeNull();
    // Back pops to the root tree.
    const back = ui.container.querySelector('button[aria-label="Back"]');
    expect(back).not.toBeNull();
    await act(async () => (back as HTMLButtonElement).click());
    expect(ui.row("Display")).not.toBeNull();
    expect(ui.row("Auto")).toBeNull();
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
    await act(async () => ui.row("Input")!.click());
    expect(ui.row("Direct Touch")?.getAttribute("aria-checked")).toBe("false");
    expect(ui.row("Trackpad")?.getAttribute("aria-checked")).toBe("true");
    expect(ui.row("Trackpad")?.querySelector('[data-symbol="checkmark"]')).not.toBeNull();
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
