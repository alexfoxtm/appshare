// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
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
  Platform: { OS: "android", select: (options: { android?: unknown }) => options.android },
  View: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityViewIsModal,
    onAccessibilityEscape,
    className,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityViewIsModal?: boolean;
    onAccessibilityEscape?: () => void;
    className?: string;
  }) => (
    <div
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-modal={accessibilityViewIsModal ? "true" : undefined}
      data-class={className}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  ActivityIndicator: () => null,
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
  useWindowDimensions: () => ({ width: 400, height: 800, fontScale: 1, scale: 2 }),
  Animated: { createAnimatedComponent: <T,>(component: T) => component },
  Pressable: ({
    children,
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    accessibilityValue,
    disabled,
    onPress,
    className,
  }: {
    children?: ReactNode | (() => ReactNode);
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean };
    accessibilityValue?: { text?: string };
    disabled?: boolean;
    onPress?: () => void;
    className?: string;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-valuetext={accessibilityValue?.text}
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      data-class={className}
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
vi.mock("uniwind", () => ({
  useResolveClassNames: () => ({ backgroundColor: "#000000" }),
}));
vi.mock("@react-navigation/native", () => ({
  useNavigation: () => ({ isFocused: () => true, navigate: vi.fn() }),
  useRoute: () => ({ name: "Mirror" }),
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
    input: { mode: "touchpad", enabled: true, onChange: vi.fn() },
    scaling: {
      mode: "fit",
      scale: 1,
      fitLabel: "Fit screen",
      fillDisabled: false,
      enabled: true,
      onSelect: vi.fn(),
      onReset: vi.fn(),
    },
    quality: { settings, busy: false, disabled: false, note: null, onChange: vi.fn() },
    frameRate: { value: 60, disabled: false, onChange: vi.fn() },
    keys: { open: false, available: true, onToggle: vi.fn() },
    selectText: { enabled: true, onSelect: vi.fn() },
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
    const callerClose = overrides.onClose;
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
                callerClose?.();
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
      await act(async () => this.row("Done")!.click());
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

it("shows the settled zoom level under Scaling and drops it at fit", async () => {
  const ui = setup();
  try {
    await ui.render({ scaling: { ...fullProps().scaling, scale: 1.5 } });
    expect(ui.text()).toContain("1.5×");
    await ui.render({ scaling: { ...fullProps().scaling, scale: 1 } });
    expect(ui.text()).not.toContain("1.0×");
    expect(ui.text()).not.toContain("×");
  } finally {
    await ui.dispose();
  }
});

it("draws every root row once, with Input, Scaling and Frame rate set in place", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.labels()).toEqual([
      "Done",
      "Spaces",
      "Keys",
      "Select text",
      "Gestures & help",
      "Reset zoom",
      "Split at fold",
      "Quality",
    ]);
    expect(ui.row("Quality")!.getAttribute("aria-valuetext")).toBe("Balanced · 15 Mbps");
    expect(ui.row("Keys")!.getAttribute("aria-valuetext")).toBe("Off");
    expect(ui.row("Spaces")!.getAttribute("aria-valuetext")).toBe("2 / 4");
    expect(ui.row("Split at fold")!.getAttribute("aria-valuetext")).toBe("On");
    // Two-way and four-way choices sit in the menu itself, no submenu.
    expect(ui.choice("Scaling")).toMatchObject({
      labels: ["Fit screen", "Fill screen"],
      picked: ["Fit screen"],
    });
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
    for (const label of ["Quality", "Spaces", "Gestures & help"]) {
      expect(ui.row(label)!.querySelector('[data-icon="chevron.right"]')).not.toBeNull();
    }
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
    // The same model on Android as on iOS: a drawn key state reads On.
    await ui.render({ keys: { open: true, available: true, onToggle: vi.fn() } });
    expect(ui.row("Keys")!.getAttribute("aria-valuetext")).toBe("On");
    expect(ui.row("Keys")!.getAttribute("aria-checked")).toBe("true");
  } finally {
    await ui.dispose();
  }
});

it("puts Send File to Mac in its own Files group as a full menu row", async () => {
  const onSendFiles = vi.fn();
  const ui = setup();
  try {
    await ui.render({ sendFiles: { onPress: onSendFiles } });
    expect(ui.text()).toContain("Files");
    expect(ui.text()).toContain("Sending files closes Mirror on this iPad.");
    const row = ui.row("Send File to Mac…");
    expect(row).not.toBeNull();
    // The same row shape as every other root row: menu item semantics and the
    // shared px-4 inset with the 16 pt icon column, not an inset settings card.
    expect(row!.getAttribute("role")).toBe("menuitem");
    const rowClass = row!.getAttribute("data-class") ?? "";
    // The action carries the raised fill across the menu; the platter's own
    // surface behind it must never be the row's fill. This suite pins Android.
    expect(rowClass).toContain("bg-card-alt");
    expect(rowClass.split(/\s+/)).not.toContain("bg-card");
    const fillTokens = new Set(["bg-card-alt", "bg-card"]);
    const shape = (className: string) =>
      className
        .split(/\s+/)
        .filter((part) => part !== "" && !fillTokens.has(part))
        .join(" ");
    expect(shape(rowClass)).toBe(shape(ui.row("Keys")!.getAttribute("data-class") ?? ""));
    for (let node = row!.parentElement; node && node !== ui.container; node = node.parentElement) {
      expect(node.getAttribute("data-class") ?? "").not.toMatch(/\bpx-/);
    }
    await act(async () => row!.click());
    expect(onSendFiles).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});

it("keeps the menu up on Send File to Mac until the stage opens the send", async () => {
  const onSendFiles = vi.fn();
  const onClose = vi.fn();
  const ui = setup();
  try {
    await ui.render({ sendFiles: { onPress: onSendFiles }, onClose });
    await act(async () => ui.row("Send File to Mac…")!.click());
    // The row asks the stage; it neither dismisses the menu nor starts a send
    // of its own, so a cancelled disconnect confirmation leaves it as it was.
    expect(onSendFiles).toHaveBeenCalledOnce();
    expect(onClose).not.toHaveBeenCalled();
    expect(ui.open()).toBe(true);
    expect(ui.row("Send File to Mac…")).not.toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("leaves the Send File row out where the build cannot send", async () => {
  const ui = setup();
  try {
    await ui.render();
    expect(ui.row("Send File to Mac…")).toBeNull();
    expect(ui.text()).not.toContain("Sending files closes Mirror on this iPad.");
  } finally {
    await ui.dispose();
  }
});

it("switches inline choices in one press and ignores the current pick", async () => {
  const ui = setup();
  const onInput = vi.fn();
  const onRate = vi.fn();
  const onResolution = vi.fn();
  const scaling = fullProps().scaling;
  try {
    await ui.render({
      scaling,
      input: { mode: "touchpad", enabled: true, onChange: onInput },
      frameRate: { value: 60, disabled: false, onChange: onRate },
      resolution: { value: 0, onChange: onResolution },
    });
    await act(async () => ui.choice("Input")!.segment("Direct Touch").click());
    expect(onInput).toHaveBeenCalledExactlyOnceWith("directTouch");
    await act(async () => ui.choice("Input")!.segment("Trackpad").click());
    expect(onInput).toHaveBeenCalledOnce();
    await act(async () => ui.choice("Frame rate")!.segment("120 fps").click());
    expect(ui.choice("Resolution")).toMatchObject({
      labels: ["Auto", "720p", "1080p", "1440p", "4K"],
      picked: ["Auto"],
    });
    await act(async () => ui.choice("Resolution")!.segment("720p").click());
    expect(onResolution).toHaveBeenCalledExactlyOnceWith(1280);
    expect(onRate).toHaveBeenCalledExactlyOnceWith(120);
    await ui.press("Fit screen");
    expect(scaling.onSelect).not.toHaveBeenCalled();
    await ui.press("Fill screen");
    expect(scaling.onSelect).toHaveBeenCalledExactlyOnceWith("fill");
    expect(ui.open()).toBe(true);
    await ui.render({
      scaling: { ...scaling, mode: "fill" },
      frameRate: { value: 120, disabled: false, onChange: onRate },
    });
    expect(ui.choice("Frame rate")!.picked).toEqual(["120 fps"]);
    expect(ui.choice("Scaling")!.picked).toEqual(["Fill screen"]);
    await ui.press("Reset zoom");
    expect(scaling.onReset).toHaveBeenCalledOnce();
    expect(ui.open()).toBe(false);
  } finally {
    await ui.dispose();
  }
});

it("disables an inline choice that cannot act and hides the device frame rate", async () => {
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
    // A window share cannot use the device cap: no dead chips, no reason line.
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.text()).not.toContain("Screen shares only.");
    expect(onRate).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});

it("keeps screen preferences separate from one Mac change per Quality pick", async () => {
  const ui = setup();
  const onRate = vi.fn();
  const onResolution = vi.fn();
  const changeField = vi.fn();
  const onChange = vi.fn();
  const quality = { settings, busy: false, disabled: false, note: null, onChange, fields: true };
  const screen = {
    frameRate: { value: 60 as const, disabled: false, onChange: onRate },
    resolution: { value: 1920 as const, onChange: onResolution },
    quality: { ...quality, changeField },
  };
  try {
    await ui.render(screen);
    await act(async () => ui.choice("Frame rate")!.segment("30 fps").click());
    await act(async () => ui.choice("Resolution")!.segment("720p").click());
    await ui.press("Quality");
    expect(changeField).not.toHaveBeenCalled();
    expect(new Set(ui.labels()).size).toBe(ui.labels().length);
    expect(ui.labels()).toContain("Mac frame rate (all devices), 30 fps");
    await ui.press("Mac frame rate (all devices), 30 fps");
    await ui.press("Mac capture scale (all devices), Standard");
    await ui.press("Mac frame rate (all devices), Auto (60 fps)");
    await ui.press("Mac capture scale (all devices), Auto (Retina)");
    expect(changeField.mock.calls).toEqual([
      ["maxFPS", 30],
      ["captureScale", 1],
      ["maxFPS", null],
      ["captureScale", null],
    ]);
    expect(onChange).not.toHaveBeenCalled();
    expect(onRate).toHaveBeenCalledExactlyOnceWith(30);
    expect(onResolution).toHaveBeenCalledExactlyOnceWith(1280);

    for (const lock of [{ busy: true }, { disabled: true }]) {
      await ui.render({ ...screen, quality: { ...screen.quality, ...lock } });
      expect(ui.row("Mac frame rate (all devices), 30 fps")!.disabled).toBe(true);
      expect(ui.row("Mac capture scale (all devices), Standard")!.disabled).toBe(true);
    }
    for (const unavailable of [quality, { ...screen.quality, fields: false }]) {
      await ui.render({ ...screen, quality: unavailable });
      expect(ui.text()).not.toContain("all devices");
      expect(ui.row("Balanced, 15 Mbps")).not.toBeNull();
    }
  } finally {
    await ui.dispose();
  }
});

it("hides the device Frame rate while a window share cannot use it", async () => {
  const ui = setup();
  const onRate = vi.fn();
  const quality = {
    settings,
    busy: false,
    disabled: false,
    note: null,
    onChange: vi.fn(),
    fields: true,
    changeField: vi.fn(),
  };
  try {
    // A window share disables the device frame rate; the Mac's own row works.
    await ui.render({ frameRate: { value: 30, disabled: true, onChange: onRate }, quality });
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.text()).not.toContain("Screen shares only.");
    await ui.press("Quality");
    expect(ui.text()).toContain("Frame rate");
    expect(ui.row("Auto. The Mac's now: 60 fps")).not.toBeNull();
    await ui.press("Back");

    // Even without the Mac's field rows the dead device chips stay hidden.
    await ui.render({
      frameRate: { value: 30, disabled: true, onChange: onRate },
      quality: { ...quality, fields: false },
    });
    expect(ui.choice("Frame rate")).toBeNull();
    expect(ui.text()).not.toContain("Screen shares only.");
  } finally {
    await ui.dispose();
  }
});

it("a window share says Direct Touch is its input", async () => {
  const ui = setup();
  try {
    await ui.render({ windowShare: true });
    expect(ui.text()).toContain("Window shares use Direct Touch.");
  } finally {
    await ui.dispose();
  }
});

it("drills into a submenu in place and Back pops exactly one level", async () => {
  const ui = setup();
  try {
    await ui.render();
    await ui.press("Spaces");
    expect(ui.labels()).toEqual(["Back", "Done"]);
    expect(ui.text()).toContain("Space rows");
    expect(ui.choice("Scaling")).toBeNull();
    expect(ui.choice("Input")).toBeNull();
    await ui.press("Back");
    expect(ui.choice("Scaling")).not.toBeNull();
    expect(ui.open()).toBe(true);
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
    await ui.press("Spaces");
    expect(ui.row("Spaces")).toBeNull();
    await ui.escape();
    // …popping the open submenu before it closes anything…
    expect(ui.open()).toBe(true);
    expect(ui.row("Spaces")).not.toBeNull();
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
        scale: 1,
        fitLabel: "Fit window",
        fillDisabled: true,
        enabled: true,
        onSelect,
      },
      keys: { open: false, available: false, onToggle: vi.fn() },
    });
    const scaling = ui.choice("Scaling")!;
    expect(scaling.picked).toEqual(["Fit window"]);
    expect(scaling.segment("Fit window").disabled).toBe(false);
    const fill = scaling.segment("Fill screen");
    expect(fill.disabled).toBe(true);
    expect(fill.getAttribute("aria-disabled")).toBe("true");
    expect(fill.getAttribute("aria-checked")).toBe("false");
    fill.click();
    expect(onSelect).not.toHaveBeenCalled();
    expect(ui.row("Reset zoom")).toBeNull();
    // No key control: the row is absent, never a dead leading "Unavailable".
    expect(ui.row("Keys")).toBeNull();
  } finally {
    await ui.dispose();
  }
});

it("offers Select text only where the native still is supported, and only while idle", async () => {
  const ui = setup();
  const onSelect = vi.fn();
  const onClose = vi.fn();
  try {
    // No native capability: the row is not drawn at all.
    await ui.render({ selectText: null });
    expect(ui.row("Select text")).toBeNull();

    // A settled picture: the press dismisses the menu first, then opens the still.
    await ui.render({ onClose, selectText: { enabled: true, onSelect } });
    expect(ui.row("Select text")).not.toBeNull();
    await act(async () => ui.row("Select text")!.click());
    expect(onClose).toHaveBeenCalledOnce();
    expect(onSelect).toHaveBeenCalledOnce();

    // Busy: the row stays, disabled, and sends nothing.
    await ui.reopen();
    await ui.render({ selectText: { enabled: false, onSelect } });
    expect(ui.row("Select text")!.disabled).toBe(true);
    ui.row("Select text")!.click();
    expect(onSelect).toHaveBeenCalledOnce();
  } finally {
    await ui.dispose();
  }
});

it("draws no row twice on any page and no entry to an empty page", async () => {
  const ui = setup();
  try {
    await ui.render();
    // A bitrate-only build has no per-field controls.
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
      selectText: null,
      spaces: null,
      split: null,
      help: null,
    });
    expect(ui.labels()).toEqual(["Done", "Reset zoom"]);
    expect(ui.choice("Scaling")).not.toBeNull();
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

it("labels a Fill crop and offers Match beside Fit and Fill", async () => {
  const ui = setup();
  const onMatch = vi.fn();
  try {
    await ui.render({
      scaling: {
        ...fullProps().scaling,
        mode: "fill",
        scale: 1.25,
        crop: { scale: 1.25, edges: ["left", "right"], dragPans: true },
      },
      match: { onPress: onMatch },
    });
    // The exact factor survives: 1.25 is never rounded to 1.3.
    expect(ui.text()).toContain("Cropped 1.25× · left and right edges hidden. Drag to pan.");
    const match = ui.row("Use the whole screen")!;
    expect(match.getAttribute("aria-valuetext")).toBe("Match this device");
    await act(async () => match.click());
    expect(onMatch).toHaveBeenCalledOnce();
    // Trackpad (or Android) keeps the crop sentence but promises no drag.
    await ui.render({
      scaling: {
        ...fullProps().scaling,
        mode: "fill",
        scale: 1.25,
        crop: { scale: 1.25, edges: ["left", "right"], dragPans: false },
      },
    });
    expect(ui.text()).toContain("Cropped 1.25× · left and right edges hidden.");
    expect(ui.text()).not.toContain("Drag to pan.");
  } finally {
    await ui.dispose();
  }
});

it("hides a row the Mac cannot use and keeps Gather a plain switch", async () => {
  const ui = setup();
  const onGather = vi.fn();
  try {
    await ui.render({
      audio: {
        state: { revision: "audio-1", sound: "on", mic: "unavailable" },
        onChange: vi.fn(),
      },
      gatherOnMatch: { value: false, onChange: onGather },
    });
    // No greyed dead end: the unusable microphone row is gone.
    expect(ui.row("Use phone mic on the Mac")).toBeNull();
    expect(ui.row("Mac audio")).not.toBeNull();
    // An offered microphone keeps the row, named as the Mac's input.
    await ui.render({
      audio: {
        state: { revision: "audio-2", sound: "off", mic: "off" },
        onChange: vi.fn(),
      },
      gatherOnMatch: { value: false, onChange: onGather },
    });
    expect(ui.row("Use phone mic on the Mac")).not.toBeNull();
    const gather = ui.container.querySelector<HTMLElement>(
      '[role="switch"][aria-label="Gather windows on Match"]',
    )!;
    expect(gather.getAttribute("aria-checked")).toBe("false");
    // The switch is the control: no selected-row fill, no checkmark.
    expect(ui.checkmarked()).not.toContain("Gather windows on Match");
    await act(async () => gather.click());
    expect(onGather).toHaveBeenCalledWith(true);
  } finally {
    await ui.dispose();
  }
});
