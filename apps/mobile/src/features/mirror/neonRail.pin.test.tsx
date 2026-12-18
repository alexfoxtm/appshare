// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * Regression pins for the Neon rail and menus (rail spec §3–§5): exact item set and order per
 * device grammar, one menu order on both platforms, grant gating that disables Keyboard and
 * Input but never removes them, outside-tap dismissal claiming the touch once, and the system
 * side bar's geometry.
 * Behaviour pins only; a red pin is a spec change needing sign-off or a real regression.
 */

import { act, type ComponentProps, type ReactNode } from "react";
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
  AppState: {
    currentState: "active",
    addEventListener: () => ({ remove: () => {} }),
  },
  Animated: {
    createAnimatedComponent: <T,>(component: T) => component,
    Value: press.Value,
    timing: press.timing,
  },
  Easing: { out: (easing: unknown) => easing, quad: "quad" },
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

/** The system bar's items are UIKit bar buttons; here each one draws as a labelled button. */
vi.mock("../../components/ui/Toolbar", () => ({
  Toolbar: Object.assign(
    (props: { readonly children?: ReactNode; readonly placement?: string }) => (
      <div data-placement={props.placement}>{props.children}</div>
    ),
    {
      Button: (props: {
        readonly accessibilityLabel: string;
        readonly disabled?: boolean;
        readonly onPress?: () => void;
      }) => (
        <button
          aria-label={props.accessibilityLabel}
          disabled={props.disabled}
          onClick={props.onPress}
        />
      ),
      Spacer: (props: { readonly flexible?: boolean }) => (
        <span data-spacer={props.flexible ? "flexible" : "fixed"} />
      ),
    },
  ),
}));
vi.mock("../../native/StackHeader", () => ({ NativeStackScreenOptions: () => null }));

import { MirrorDismissLayer, MirrorKeyStrip, MirrorTopBar } from "./MirrorChromeSurface";
import { MirrorSystemBar } from "./MirrorSystemBar";
import { MirrorOverflowMenu } from "./MirrorOverflowMenu";
import { MirrorOverflowMenu as MirrorOverflowMenuIos } from "./MirrorOverflowMenu.ios";
import { deriveMirrorChrome } from "./mirrorChrome.ts";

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

test("the rail keeps its exact item set and order per device grammar", async () => {
  const rows = [
    {
      grammar: "system side bar",
      node: (
        <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />
      ),
      // Disconnect leads at the top, the session actions follow, then Keyboard
      // and More close the rail at the foot (#399's one shared order).
      expected: [
        "Disconnect",
        "Open display options",
        "Switch to Trackpad",
        "Show keyboard",
        "More options",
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

test("the Match offer joins the system bar only when the stage offers it", async () => {
  const onMatch = vi.fn();
  const withMatch = await render(
    <MirrorSystemBar
      {...railActions}
      shown
      keyboard={fullKeyboard}
      inputMode={fullInputMode}
      match={{ onPress: onMatch }}
    />,
  );
  try {
    // Right after Display: the offer shares that display, it is not a mode.
    // Keyboard and More stay at the foot (#399's one shared order).
    expect(withMatch.labels()).toEqual([
      "Disconnect",
      "Open display options",
      "Match this device",
      "Switch to Trackpad",
      "Show keyboard",
      "More options",
    ]);
    await act(async () => withMatch.button("Match this device")!.click());
    expect(onMatch).toHaveBeenCalledOnce();
  } finally {
    await withMatch.dispose();
  }
  const without = await render(
    <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />,
  );
  try {
    expect(without.button("Match this device")).toBeNull();
  } finally {
    await without.dispose();
  }
});

test("the system side bar is one trailing group with no spacer items", async () => {
  const view = await render(
    <MirrorSystemBar {...railActions} shown keyboard={fullKeyboard} inputMode={fullInputMode} />,
  );
  try {
    // The spec forbids manual spacers: the group is the system's own layout,
    // and UIKit owns its frame inside the safe area.
    expect(view.container.querySelectorAll("[data-spacer]")).toHaveLength(0);
    const groups = [...view.container.querySelectorAll("[data-placement]")];
    expect(groups.map((group) => group.getAttribute("data-placement"))).toEqual(["right"]);
    const labels = view.labels();
    expect(labels[0]).toBe("Disconnect");
    expect(labels[labels.length - 1]).toBe("More options");
  } finally {
    await view.dispose();
  }
});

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
  scale: 1,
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
 * state: Window (a window is offered), Gather, the dedicated Resolution
 * control, both audio features and Reset zoom.
 */
const everyRow = {
  onOpenWindow: noop,
  gatherOnMatch: { value: true, onChange: noop },
  resolution: { value: 1920 as const, onChange: noop },
  audio: { state: audioRow("on", "off"), onChange: noop },
  scaling: { ...scalingRow, onReset: noop },
};

type MenuProps = ComponentProps<typeof MirrorOverflowMenu>;

function menuProps(extra: Partial<MenuProps> = {}): MenuProps {
  return {
    rect: { x: 98, y: 120, width: 280, height: 440 },
    page: "root",
    onPage: noop,
    onClose: noop,
    onEscape: noop,
    input: { mode: "touchpad", enabled: true, onChange: noop },
    scaling: scalingRow,
    quality: qualityRow,
    frameRate: { value: 60, disabled: false, onChange: noop },
    keys: { open: false, available: true, onToggle: noop },
    spaces: { value: "2 / 4", row: <span>Space rows</span> },
    split: { value: true, onChange: noop },
    help: noop,
    ...extra,
  };
}

/** Root rows in draw order: menu rows plus the inline choice groups. */
function menuOrder(container: HTMLElement): string[] {
  return [
    ...container.querySelectorAll('[role="menuitem"],[role="radiogroup"],[role="switch"]'),
  ].map((element) => element.getAttribute("aria-label")!);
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
    "Spaces",
    "Keys",
    "Gestures & help",
    "Input",
    "Scaling",
    "Split at fold",
    "Quality",
    "Frame rate",
  ];
  // Each scenario is a state the stage can really pass: screen-only rows
  // (Resolution) need a screen share, Gather needs an offered screen, Reset
  // needs a zoomed picture, and a window share hides the device frame rate
  // when the Mac owns it.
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
        "Spaces",
        "Keys",
        "Gestures & help",
        "Input",
        "Mac audio",
        "Use phone mic on the Mac",
        "Gather windows on Match",
        "Scaling",
        "Reset zoom",
        "Split at fold",
        "Quality",
        "Frame rate",
        "Resolution",
      ],
      values: {
        "Mac audio": "On",
        "Use phone mic on the Mac": "Off",
      },
      picks: { Resolution: ["1080p"], "Frame rate": ["60 fps"] },
    },
    {
      name: "window share: the rail owns Input and the Mac owns Frame rate",
      props: menuProps({
        onOpenWindow: noop,
        input: undefined,
        frameRate: { value: "auto", disabled: true, onChange: noop },
        quality: { ...qualityRow, fields: true, changeField: noop },
      }),
      expected: [
        "Window",
        "Spaces",
        "Keys",
        "Gestures & help",
        "Scaling",
        "Split at fold",
        "Quality",
      ],
      values: { Quality: "Balanced · 15 Mbps" },
      picks: { Scaling: ["Fit screen"] },
    },
    {
      name: "audio pending and unavailable",
      props: menuProps({ audio: { state: audioRow("pending", "unavailable"), onChange: noop } }),
      expected: [
        "Spaces",
        "Keys",
        "Gestures & help",
        "Input",
        "Mac audio",
        "Scaling",
        "Split at fold",
        "Quality",
        "Frame rate",
      ],
      values: { "Mac audio": "Cancel request" },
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
      node: (props: MenuProps) => <MirrorOverflowMenu {...props} />,
    },
    {
      name: "ios",
      node: (props: MenuProps) => <MirrorOverflowMenuIos {...props} />,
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

test("Quality separates Mac settings from device screen preferences", async () => {
  const page = (extra: Record<string, unknown>) =>
    menuProps({
      page: "quality" as const,
      quality: {
        settings,
        busy: false,
        disabled: false,
        note: null,
        onChange: noop,
        fields: true,
        changeField: noop,
      },
      ...extra,
    });

  const screen = await render(
    <MirrorOverflowMenu {...page({ resolution: { value: 1920, onChange: noop } })} />,
  );
  try {
    expect(screen.container.textContent).toContain("Mac frame rate (all devices)");
    expect(screen.container.textContent).toContain("Mac capture scale (all devices)");
    expect(screen.container.querySelector('[role="radiogroup"]')).toBeNull();
    expect(screen.container.textContent).not.toContain("Resolution");
  } finally {
    await screen.dispose();
  }

  // A window share disables the device cap and keeps both Mac fields.
  const windowShare = await render(
    <MirrorOverflowMenu
      {...page({ frameRate: { value: "auto", disabled: true, onChange: noop } })}
    />,
  );
  try {
    expect(windowShare.container.textContent).toContain("Frame rate");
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

test("before sharing, the root keeps the only Frame rate control", async () => {
  const view = await render(
    <MirrorOverflowMenu
      {...menuProps({
        page: "quality" as const,
        quality: {
          settings,
          busy: false,
          disabled: false,
          note: null,
          onChange: noop,
          fields: true,
          changeField: noop,
        },
      })}
    />,
  );
  try {
    expect(view.container.textContent).not.toContain("Frame rate");
  } finally {
    await view.dispose();
  }
});

test("without a grant Keyboard and Input disable but stay and Keys is absent; a grant enables them", async () => {
  const onKeyboard = vi.fn();
  const onInput = vi.fn();
  const onKeys = vi.fn();
  const onKey = vi.fn();

  // Without a grant: every input surface is drawn, disabled, and refuses.
  const locked = await render(
    <>
      <MirrorSystemBar
        {...railActions}
        shown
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
    // Present but disabled on the bar…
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
    // …and Keys is absent: no key control means no dead row to press.
    const keysRow = locked.container.querySelector(
      'button[role="menuitem"][aria-label="Keys"]',
    ) as HTMLButtonElement | null;
    expect(keysRow).toBeNull();
    // …and the key strip draws its keys disabled instead of hiding them.
    const stripKeys = [
      ...locked.container.querySelectorAll('[aria-label="Key row"] button'),
    ] as HTMLButtonElement[];
    expect(stripKeys.length).toBeGreaterThan(0);
    for (const key of stripKeys) expect(key.disabled).toBe(true);
    await act(async () => {
      keyboard.click();
      railToggle.click();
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
      <MirrorSystemBar
        {...railActions}
        shown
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

test("the menu's scrim dims the picture it covers", async () => {
  // On a wide inner screen the More panel can cover most of the picture: the
  // dim is what says the picture behind it is not interactive.
  const view = await render(<MirrorDismissLayer testID="mirror-menu-scrim" dim onDismiss={noop} />);
  try {
    const layer = view.container.querySelector('[data-testid="mirror-menu-scrim"]')!;
    expect(JSON.parse(layer.getAttribute("data-style") ?? "{}")).toMatchObject({
      backgroundColor: "rgba(0,0,0,0.45)",
    });
  } finally {
    await view.dispose();
  }
});

test("the system side bar floats and the picture keeps off the fold", () => {
  // The bar's column is part of the stage's own safe area; the left inset differs.
  const stageSafe = { top: 32, bottom: 20, left: 12, right: 64 };
  const cases = [
    { posture: "open landscape", window: { width: 1350, height: 900 }, fold: null, ime: 0 },
    { posture: "small window", window: { width: 841, height: 673 }, fold: null, ime: 0 },
    { posture: "book, fold active", window: { width: 1350, height: 900 }, fold: 671, ime: 0 },
    { posture: "keyboard up", window: { width: 1350, height: 900 }, fold: null, ime: 400 },
  ];
  for (const entry of cases) {
    const { width, height } = entry.window;
    const chrome = deriveMirrorChrome({
      window: entry.window,
      safeArea: { top: 32, bottom: 20, left: 0, right: 0 },
      platform: "ios",
      hinge:
        entry.fold === null
          ? null
          : {
              orientation: "vertical",
              bent: true,
              rect: { x: entry.fold, y: 0, width: 8, height },
            },
      keyboardReservedHeight: entry.ime,
      metrics: {
        ...entry.window,
        safeArea: stageSafe,
        hasHinge: true,
        horizontalSizeClass: "regular",
        verticalBarEdge: "right",
      },
    });
    expect(chrome.vertical, entry.posture).toBe(true);
    expect(chrome.topBar, entry.posture).toBeNull();
    // Flush to the hardware edge, full height, as wide as the bar's inset.
    expect(chrome.sideBar, entry.posture).toEqual({ x: width - 64, y: 0, width: 64, height });
    // The bar floats over the picture: it reserves no column, so the picture
    // runs under it to the window edge and still keeps off the fold.
    const right = chrome.content.x + chrome.content.width;
    expect(right, `${entry.posture} picture edge`).toBeLessThanOrEqual(width);
    expect(chrome.content.x, `${entry.posture} leading`).toBeGreaterThanOrEqual(12);
    if (entry.fold !== null) {
      const clear = chrome.content.x >= entry.fold + 8 || right <= entry.fold;
      expect(clear, `${entry.posture} off the fold`).toBe(true);
    } else {
      expect(chrome.content.x, entry.posture).toBe(12);
      expect(right, entry.posture).toBe(width);
    }
    expect(chrome.content.y + chrome.content.height, entry.posture).toBeLessThanOrEqual(
      height - Math.max(20, entry.ime),
    );
  }
});
