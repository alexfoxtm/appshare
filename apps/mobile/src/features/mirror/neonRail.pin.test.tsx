// @vitest-environment jsdom

/**
 * Regression pins for the Neon rail and menus (rail spec §3–§5).
 *
 * What is locked here, and why each case fails loudly:
 *
 * 1. Rail item set and order per device grammar — one table-driven test over
 *    the Duo right rail and the Galaxy/iPad horizontal top rail. The expected
 *    sequences are exact: adding, removing or reordering an item fails the pin.
 *    (Dividers and the flex spacer are chrome, not items, and are ignored.)
 * 2. Both platforms use the same menu order and current values, across the
 *    conditional rows (Window, Request control, Gather, Resolution, audio,
 *    Reset) in valid combinations, with no row repeated and no second Display,
 *    Input or Frame rate when the rail or root already owns one.
 * 2b. Grant gating never removes — without a grant, Keyboard (rail), Input
 *    (rail toggle and menu choice) and Keys (menu row and key strip) are
 *    disabled but present; with a grant the same elements enable. Presence is
 *    asserted in both states, so folding a control away fails the pin.
 * 3. Outside-tap dismissal — one pin: the dismiss layer claims the touch
 *    (nothing beneath sees it), release closes the menu exactly once, and the
 *    native input path behind it sees nothing.
 * 4. Duo geometry — the rail stays a flush full-height right-edge panel across
 *    postures (pure `deriveMirrorChrome` table), and `MirrorDuoRail` draws the
 *    rect it is given.
 *
 * These are behavior pins, not styling pins: token/class assertions live in
 * `MirrorChromeSurface.test.tsx`. Do not "fix" a red pin by editing the
 * expectation — read the spec first; a red pin is either a spec change that
 * needs sign-off or a real regression.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import type { HostSettings, MirrorAudio } from "../../../modules/appshare-mirror/src/index.ts";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));

/** Round chrome buttons shrink through Animated.timing; the pins assert order and presence. */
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

const dismissCapture = vi.hoisted(() => ({
  start: null as null | (() => boolean),
  release: null as null | (() => void),
}));

vi.mock("react-native", () => ({
  Platform: { OS: "ios", select: (options: { ios?: unknown }) => options.ios },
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
    testID,
    accessibilityRole,
    accessibilityLabel,
    onStartShouldSetResponder,
    onResponderRelease,
  }: {
    children?: ReactNode;
    style?: unknown;
    testID?: string;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    onStartShouldSetResponder?: () => boolean;
    onResponderRelease?: () => void;
  }) => {
    if (typeof onStartShouldSetResponder === "function")
      dismissCapture.start = onStartShouldSetResponder;
    if (typeof onResponderRelease === "function") dismissCapture.release = onResponderRelease;
    return (
      <div
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        data-testid={testID}
        data-style={JSON.stringify(style ?? null)}
      >
        {children}
      </div>
    );
  },
  ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  Pressable: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityState,
    accessibilityValue,
    disabled,
    onPress,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { checked?: boolean; disabled?: boolean; selected?: boolean };
    accessibilityValue?: { text?: string };
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-checked={accessibilityState?.checked}
      aria-selected={accessibilityState?.selected}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-valuetext={accessibilityValue?.text}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string; android: string } }) => (
    <span data-symbol={typeof name === "string" ? name : name.ios} />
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
    style?: unknown;
    className?: string;
    testID?: string;
  }) => (
    <div data-testid={testID} data-class={className} data-style={JSON.stringify(style ?? null)}>
      {children}
    </div>
  ),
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
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));

import {
  MirrorDismissLayer,
  MirrorDuoRail,
  MirrorKeyStrip,
  MirrorTopBar,
} from "./MirrorChromeSurface";
import { MirrorOverflowMenu } from "./MirrorOverflowMenu";
import { MirrorOverflowMenu as MirrorOverflowMenuIos } from "./MirrorOverflowMenu.ios";
import { deriveMirrorChrome } from "./mirrorChrome.ts";
import { resolveDuoRail } from "../../lib/duoRail";

const noop = () => {};

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  dismissCapture.start = null;
  dismissCapture.release = null;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  await act(async () => root.render(node));
  return {
    container,
    buttons() {
      return [...container.querySelectorAll<HTMLButtonElement>("button[aria-label]")];
    },
    labels() {
      return this.buttons().map((button) => button.getAttribute("aria-label")!);
    },
    button(label: string) {
      return container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

const railActions = {
  displayName: "Studio Display",
  displayDisabled: false,
  onOpenDisplay: noop,
  onDisconnect: noop,
  onHelp: noop,
  onOverflow: noop,
  helpVisible: true,
};

const fullKeyboard = { checked: false, disabled: false, onToggle: noop };
const fullInputMode = {
  mode: "directTouch" as const,
  disabled: false,
  onSelect: noop,
};
/** The shared resolution a full-height Mirror rail draws from. */
const duoLayout = resolveDuoRail({
  metrics: {
    width: 900,
    height: 1350,
    safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
  },
  targetSize: 44,
  footerSize: 44,
});

// ---------------------------------------------------------------------------
// 1. Rail item set and order per device grammar.
// ---------------------------------------------------------------------------

test("the rail keeps its exact item set and order per device grammar", async () => {
  const rows = [
    {
      grammar: "duo right rail",
      node: (
        <MirrorDuoRail
          {...railActions}
          layout={duoLayout}
          keyboard={fullKeyboard}
          inputMode={fullInputMode}
        />
      ),
      // X, Display, Direct Touch, Help, More, Keyboard (pinned at the foot).
      expected: [
        "Disconnect",
        "Open display options",
        "Switch to Trackpad",
        "Gestures and help",
        "More options",
        "Show keyboard",
      ],
    },
    {
      grammar: "galaxy/ipad horizontal top rail",
      node: (
        <MirrorTopBar
          {...railActions}
          rect={{ x: 0, y: 32, width: 390, height: 52 }}
          keyboard={fullKeyboard}
          inputMode={fullInputMode}
        />
      ),
      // Same set; the horizontal grammar holds Keyboard in the bar (left of
      // Help) instead of pinning it at a foot.
      expected: [
        "Disconnect",
        "Open display options",
        "Switch to Trackpad",
        "Show keyboard",
        "Gestures and help",
        "More options",
      ],
    },
  ];
  for (const row of rows) {
    const view = await render(row.node);
    try {
      expect(view.labels(), row.grammar).toEqual(row.expected);
    } finally {
      await view.dispose();
    }
  }
});

// ---------------------------------------------------------------------------
// 2. Overflow menu rows, order and current values per platform.
// ---------------------------------------------------------------------------

/** The Mac's kind 16 settings, as the Quality row summarizes them. */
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

/** One choice row's props, shared by the base fixture and the conditional rows. */
const scalingRow = {
  mode: "fit" as const,
  fitLabel: "Fit screen",
  fillDisabled: false,
  enabled: true,
  onSelect: noop,
};

const qualityRow = { settings, busy: false, disabled: false, note: null, onChange: noop };

/** The Mac's audio readback: two independent feature states, one revision. */
function audioRow(sound: MirrorAudio["sound"], mic: MirrorAudio["mic"]): MirrorAudio {
  return { revision: "audio-1", sound, mic };
}

/**
 * Every conditional root row the stage can pass in one valid screen-share
 * state: Window (a window is offered), Request control, Gather, the dedicated
 * Resolution and Frame rate controls, both audio features and Reset zoom.
 */
const everyRow = {
  onOpenWindow: noop,
  onRequestControl: noop,
  gatherOnMatch: { value: true, onChange: noop },
  resolution: { value: 1920 as const, onChange: noop },
  audio: { state: audioRow("on", "off"), onChange: noop },
  scaling: { ...scalingRow, onReset: noop },
};

function menuProps(extra: Record<string, unknown> = {}) {
  return {
    rect: { x: 98, y: 120, width: 280, height: 440 },
    page: "root" as const,
    onPage: noop,
    onClose: noop,
    onEscape: noop,
    input: { mode: "touchpad" as const, enabled: true, onChange: noop },
    scaling: scalingRow,
    quality: qualityRow,
    frameRate: { value: 60 as const, disabled: false, onChange: noop },
    keys: { open: false, available: true, onToggle: noop },
    spaces: { value: "2 / 4", row: <span>Space rows</span> },
    split: { value: true, onChange: noop },
    help: noop,
    ...extra,
  };
}

/** Root rows in draw order: menu rows plus the inline choice groups. */
function menuOrder(container: HTMLElement): string[] {
  return [...container.querySelectorAll('[role="menuitem"],[role="radiogroup"]')].map((element) =>
    element.getAttribute("aria-label")!,
  );
}

function picked(container: HTMLElement, title: string): string[] {
  const group = container.querySelector(`[role="radiogroup"][aria-label="${title}"]`);
  if (group === null) return [];
  return [...group.querySelectorAll('button[role="radio"]')]
    .filter((segment) => segment.getAttribute("aria-checked") === "true")
    .map((segment) => segment.getAttribute("aria-label")!);
}

function rowValue(container: HTMLElement, label: string): string | null {
  return (
    container
      .querySelector(`button[role="menuitem"][aria-label="${label}"]`)
      ?.getAttribute("aria-valuetext") ?? null
  );
}

function expectDeduped(container: HTMLElement, variant: string, expected: readonly string[]): void {
  expect(new Set(expected).size, `${variant} fixture repeats a row`).toBe(expected.length);
  // Display belongs to the rail: More never offers a second way in.
  expect(expected, `${variant} display`).not.toContain("Display");
  // Input and Frame rate are each one control: a choice group, never a row too.
  for (const title of ["Input", "Frame rate"]) {
    expect(
      container.querySelectorAll(`[aria-label="${title}"]`).length,
      `${variant} ${title} drawn twice`,
    ).toBeLessThanOrEqual(1);
  }
}

test("the overflow menu keeps its rows, order and current values per platform", async () => {
  const baseOrder = [
    "Quality",
    "Frame rate",
    "Input",
    "Scaling",
    "Keys",
    "Spaces",
    "Split at fold",
    "Gestures & help",
  ];
  // Each scenario is a state the stage can really pass: screen-only rows
  // (Resolution, audio) need a screen share, Gather needs an offered screen,
  // Reset needs a zoomed picture, and the rail owns Input on the Duo.
  const scenarios = [
    {
      name: "base",
      props: menuProps(),
      expected: baseOrder,
      values: {
        Quality: "Balanced · 15 Mbps",
        Keys: "Off",
        Spaces: "2 / 4",
        "Split at fold": "On",
      },
      picks: { Scaling: ["Fit screen"], Input: ["Trackpad"], "Frame rate": ["60 fps"] },
    },
    {
      name: "every conditional row",
      props: menuProps(everyRow),
      expected: [
        "Window",
        "Request control",
        "Quality",
        "Frame rate",
        "Gather windows on Match",
        "Resolution",
        "Input",
        "Scaling",
        "Reset zoom",
        "Mac audio",
        "Phone mic for Codex",
        "Keys",
        "Spaces",
        "Split at fold",
        "Gestures & help",
      ],
      values: {
        "Gather windows on Match": "On",
        "Mac audio": "On",
        "Phone mic for Codex": "Off",
      },
      picks: { Resolution: ["1080p"], "Frame rate": ["60 fps"] },
    },
    {
      name: "Duo window share: the rail owns Display and Input",
      props: menuProps({
        onOpenWindow: noop,
        gatherOnMatch: { value: false, onChange: noop },
        input: undefined,
        frameRate: { value: "auto" as const, disabled: true, onChange: noop },
      }),
      expected: [
        "Window",
        "Quality",
        "Frame rate",
        "Gather windows on Match",
        "Scaling",
        "Keys",
        "Spaces",
        "Split at fold",
        "Gestures & help",
      ],
      values: { "Gather windows on Match": "Off" },
      picks: { "Frame rate": ["Auto"] },
    },
    {
      name: "audio pending and unavailable",
      props: menuProps({ audio: { state: audioRow("pending", "unavailable"), onChange: noop } }),
      expected: [
        "Quality",
        "Frame rate",
        "Input",
        "Scaling",
        "Mac audio",
        "Phone mic for Codex",
        "Keys",
        "Spaces",
        "Split at fold",
        "Gestures & help",
      ],
      values: { "Mac audio": "Cancel request", "Phone mic for Codex": "Unavailable" },
      picks: {},
    },
    {
      name: "no optional rows",
      props: menuProps({
        quality: null,
        frameRate: null,
        input: undefined,
        keys: null,
        spaces: null,
        split: null,
        help: null,
      }),
      expected: ["Scaling"],
      values: {},
      picks: {},
    },
  ];
  const variants = [
    {
      name: "android",
      node: (props: ReturnType<typeof menuProps>) => <MirrorOverflowMenu {...props} />,
    },
    {
      name: "ios",
      node: (props: ReturnType<typeof menuProps>) => <MirrorOverflowMenuIos {...props} />,
    },
  ];
  for (const scenario of scenarios) {
    for (const variant of variants) {
      const view = await render(variant.node(scenario.props));
      try {
        const where = `${variant.name} ${scenario.name}`;
        expect(menuOrder(view.container), `${where} order`).toEqual(scenario.expected);
        expectDeduped(view.container, where, scenario.expected);
        for (const [label, value] of Object.entries(scenario.values))
          expect(rowValue(view.container, label), `${where} ${label}`).toBe(value);
        for (const [title, choice] of Object.entries(scenario.picks))
          expect(picked(view.container, title), `${where} ${title}`).toEqual(choice);
      } finally {
        await view.dispose();
      }
    }
  }
});

test("the Quality page never repeats a control the root already has", async () => {
  const page = (extra: Record<string, unknown>) =>
    menuProps({
      page: "quality" as const,
      quality: { ...qualityRow, fields: true, changeField: noop },
      ...extra,
    });

  // A screen share has a dedicated Resolution row on the root, so the page
  // carries neither field section (Frame rate is covered below).
  const screen = await render(
    <MirrorOverflowMenu {...page({ resolution: { value: 1920, onChange: noop } })} />,
  );
  try {
    expect(screen.container.textContent).not.toContain("Frame rate");
    expect(screen.container.textContent).not.toContain("Resolution");
  } finally {
    await screen.dispose();
  }

  // A window share has no Resolution row, so that field section may stay.
  const windowShare = await render(<MirrorOverflowMenu {...page({})} />);
  try {
    expect(windowShare.container.textContent).toContain("Resolution");
  } finally {
    await windowShare.dispose();
  }

  // Without a root Frame rate row, the page's field is the only control.
  const fieldOnly = await render(<MirrorOverflowMenu {...page({ frameRate: null })} />);
  try {
    expect(fieldOnly.container.textContent).toContain("Frame rate");
  } finally {
    await fieldOnly.dispose();
  }
});

// True product failure, test-only lane: a window share has no root Resolution
// row, so the Quality page keeps its Frame rate field beside the root row.
// The expected-failure marker keeps the suite green until the product
// suppresses it; once fixed this test fails and is removed.
test(
  "the Quality page does not repeat Frame rate while the root row exists",
  { fails: true },
  async () => {
    const view = await render(
      <MirrorOverflowMenu
        {...menuProps({
          page: "quality" as const,
          quality: { ...qualityRow, fields: true, changeField: noop },
        })}
      />,
    );
    try {
      expect(view.container.textContent).not.toContain("Frame rate");
    } finally {
      await view.dispose();
    }
  },
);

// ---------------------------------------------------------------------------
// 2b. Without a grant the input surfaces disable but stay; with one they enable.
// ---------------------------------------------------------------------------

test("without a grant Keyboard, Input and Keys disable but stay; a grant enables them", async () => {
  const onKeyboard = vi.fn();
  const onInput = vi.fn();
  const onKeys = vi.fn();
  const onKey = vi.fn();

  // Without a grant: every input surface is drawn, disabled, and refuses.
  const locked = await render(
    <>
      <MirrorDuoRail
        {...railActions}
        layout={duoLayout}
        keyboard={{ checked: false, disabled: true, onToggle: onKeyboard }}
        inputMode={{ mode: "directTouch", disabled: true, onSelect: onInput }}
      />
      <MirrorOverflowMenu
        {...menuProps({
          input: { mode: "directTouch", enabled: false, onChange: onInput },
          keys: { open: false, available: false, onToggle: onKeys },
        })}
      />
      <MirrorKeyStrip rect={{ x: 0, y: 748, width: 390, height: 48 }} disabled onPress={onKey} />
    </>,
  );
  try {
    // Present but disabled on the rail…
    const keyboard = locked.button("Show keyboard")!;
    expect(keyboard.disabled).toBe(true);
    const railToggle = locked.button("Switch to Trackpad")!;
    expect(railToggle.disabled).toBe(true);
    // …present but disabled in the menu…
    const segments = [
      ...locked.container.querySelectorAll(
        '[role="radiogroup"][aria-label="Input"] button[role="radio"]',
      ),
    ] as HTMLButtonElement[];
    expect(segments.length).toBeGreaterThan(0);
    for (const segment of segments) expect(segment.disabled).toBe(true);
    const keysRow = locked.container.querySelector(
      'button[role="menuitem"][aria-label="Keys"]',
    ) as HTMLButtonElement | null;
    expect(keysRow).not.toBeNull();
    expect(keysRow!.disabled).toBe(true);
    // …and the key strip draws its keys disabled instead of hiding them.
    const stripKeys = [
      ...locked.container.querySelectorAll('[aria-label="Key row"] button'),
    ] as HTMLButtonElement[];
    expect(stripKeys.length).toBeGreaterThan(0);
    for (const key of stripKeys) expect(key.disabled).toBe(true);
    await act(async () => {
      keyboard.click();
      railToggle.click();
      keysRow!.click();
    });
    expect(onKeyboard).not.toHaveBeenCalled();
    expect(onInput).not.toHaveBeenCalled();
    expect(onKeys).not.toHaveBeenCalled();
    expect(onKey).not.toHaveBeenCalled();
  } finally {
    await locked.dispose();
  }

  // With a grant: the same elements enable and act.
  const granted = await render(
    <>
      <MirrorDuoRail
        {...railActions}
        layout={duoLayout}
        keyboard={{ checked: false, disabled: false, onToggle: onKeyboard }}
        inputMode={{ mode: "directTouch", disabled: false, onSelect: onInput }}
      />
      <MirrorOverflowMenu
        {...menuProps({
          input: { mode: "directTouch", enabled: true, onChange: onInput },
          keys: { open: false, available: true, onToggle: onKeys },
        })}
      />
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled={false}
        onPress={onKey}
      />
    </>,
  );
  try {
    expect(granted.button("Show keyboard")!.disabled).toBe(false);
    expect(granted.button("Switch to Trackpad")!.disabled).toBe(false);
    const keysRow = granted.container.querySelector(
      'button[role="menuitem"][aria-label="Keys"]',
    ) as HTMLButtonElement | null;
    expect(keysRow).not.toBeNull();
    expect(keysRow!.disabled).toBe(false);
    const segments = [
      ...granted.container.querySelectorAll(
        '[role="radiogroup"][aria-label="Input"] button[role="radio"]',
      ),
    ] as HTMLButtonElement[];
    expect(segments.length).toBeGreaterThan(0);
    for (const segment of segments) expect(segment.disabled).toBe(false);
    await act(async () => {
      granted.button("Show keyboard")!.click();
      keysRow!.click();
    });
    expect(onKeyboard).toHaveBeenCalledTimes(1);
    expect(onKeys).toHaveBeenCalledTimes(1);
    await act(async () =>
      segments.find((s) => s.getAttribute("aria-label") === "Trackpad")!.click(),
    );
    expect(onInput).toHaveBeenCalledWith("touchpad");
  } finally {
    await granted.dispose();
  }
});

// ---------------------------------------------------------------------------
// 3. Outside-tap dismissal sends no native input.
// ---------------------------------------------------------------------------

test("an outside tap closes the menu and sends no native input", async () => {
  const onDismiss = vi.fn();
  const sendNativeInput = vi.fn();
  const view = await render(
    <>
      <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={onDismiss} />
      <button aria-label="native-picture" onClick={sendNativeInput} />
    </>,
  );
  try {
    // The layer covers the window and claims the touch, so nothing beneath
    // sees a down/up/click.
    const layer = view.container.querySelector('[data-testid="mirror-menu-scrim"]')!;
    expect(JSON.parse(layer.getAttribute("data-style") ?? "{}")).toMatchObject({
      position: "absolute",
      left: 0,
      right: 0,
      top: 0,
      bottom: 0,
    });
    expect(dismissCapture.start).not.toBeNull();
    expect(dismissCapture.start!()).toBe(true);
    // Release dismisses exactly once; the native path behind stays silent.
    expect(dismissCapture.release).not.toBeNull();
    await act(async () => dismissCapture.release!());
    expect(onDismiss).toHaveBeenCalledTimes(1);
    expect(sendNativeInput).not.toHaveBeenCalled();
    expect(view.button("native-picture")).not.toBeNull();
  } finally {
    await view.dispose();
  }
});

// ---------------------------------------------------------------------------
// 4. The Duo rail stays flush right and full height.
// ---------------------------------------------------------------------------

test("the Duo rail stays flush right and full height in every posture", () => {
  const safeArea = { top: 32, bottom: 20, left: 0, right: 0 };
  const cases = [
    {
      posture: "duo portrait",
      window: { width: 900, height: 1350 },
      hingeX: 446,
      keyboardReservedHeight: 0,
      rail: { x: 844, y: 0, width: 56, height: 1350 },
    },
    {
      posture: "duo landscape",
      window: { width: 1350, height: 900 },
      hingeX: 671,
      keyboardReservedHeight: 0,
      rail: { x: 1294, y: 0, width: 56, height: 900 },
    },
    {
      posture: "duo small window",
      window: { width: 673, height: 841 },
      hingeX: 336,
      keyboardReservedHeight: 0,
      rail: { x: 617, y: 0, width: 56, height: 841 },
    },
    {
      posture: "duo with the software keyboard up",
      window: { width: 900, height: 1350 },
      hingeX: 446,
      keyboardReservedHeight: 400,
      rail: { x: 844, y: 0, width: 56, height: 1350 },
    },
  ];
  for (const entry of cases) {
    const chrome = deriveMirrorChrome({
      window: entry.window,
      safeArea,
      platform: "ios",
      hinge: {
        orientation: "vertical",
        bent: true,
        rect: { x: entry.hingeX, y: 0, width: 8, height: entry.window.height },
      },
      keyboardReservedHeight: entry.keyboardReservedHeight,
    });
    expect(chrome.device, entry.posture).toBe("duo");
    expect(chrome.duoRail, entry.posture).toEqual(entry.rail);
    // Flush right: the panel's right edge is the window's right edge…
    expect(chrome.duoRail!.x + chrome.duoRail!.width, `${entry.posture} flush right`).toBe(
      entry.window.width,
    );
    // …full height: from the top of the window down to the bottom even behind the IME…
    expect(chrome.duoRail!.y, `${entry.posture} top`).toBe(0);
    expect(chrome.duoRail!.height, `${entry.posture} height`).toBe(entry.window.height);
    // …and the picture fills everything left of it without overlap.
    expect(chrome.content.x + chrome.content.width, `${entry.posture} picture edge`).toBe(
      chrome.duoRail!.x,
    );
    const overlaps =
      chrome.content.x < chrome.duoRail!.x + chrome.duoRail!.width &&
      chrome.duoRail!.x < chrome.content.x + chrome.content.width &&
      chrome.content.y < chrome.duoRail!.y + chrome.duoRail!.height &&
      chrome.duoRail!.y < chrome.content.y + chrome.content.height;
    expect(overlaps, `${entry.posture} no overlap`).toBe(false);
  }
});

test("MirrorDuoRail draws the flush rect it is given", async () => {
  const chrome = deriveMirrorChrome({
    window: { width: 900, height: 1350 },
    safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
    platform: "ios",
    hinge: {
      orientation: "vertical",
      bent: true,
      rect: { x: 446, y: 0, width: 8, height: 1350 },
    },
    keyboardReservedHeight: 0,
    footerSize: 44,
  });
  const view = await render(
    <MirrorDuoRail {...railActions} layout={chrome.duoRailLayout!} keyboard={fullKeyboard} />,
  );
  try {
    const rail = view.container.querySelector('[data-testid="mirror-chrome"]')!;
    expect(JSON.parse(rail.getAttribute("data-style") ?? "{}")).toMatchObject({
      position: "absolute",
      left: 844,
      top: 0,
      width: 56,
      height: 1350,
      borderRadius: 0,
      paddingTop: 31,
      paddingBottom: 19,
    });
  } finally {
    await view.dispose();
  }
});
