// @vitest-environment jsdom

/**
 * The a11y pass over the Mirror and connection surfaces: every control names
 * itself, carries its role and state, and the key surfaces keep their layout
 * at the largest supported font scale (2.0 in this suite) by wrapping or
 * dropping the name — never by clipping or overlapping.
 */

import { act, type ReactNode, type RefObject } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("react-native", () => {
  const a11y = (props: {
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityValue?: { text?: string };
    accessibilityState?: {
      disabled?: boolean;
      selected?: boolean;
      checked?: boolean;
      expanded?: boolean;
      busy?: boolean;
    };
    accessibilityHint?: string;
    disabled?: boolean;
  }) => ({
    role: props.accessibilityRole,
    "aria-label": props.accessibilityLabel,
    "aria-valuetext": props.accessibilityValue?.text,
    "aria-disabled": props.accessibilityState?.disabled ?? props.disabled,
    "aria-selected": props.accessibilityState?.selected,
    "aria-checked": props.accessibilityState?.checked,
    "aria-expanded": props.accessibilityState?.expanded,
    "aria-busy": props.accessibilityState?.busy,
    "aria-description": props.accessibilityHint,
  });
  return {
    Platform: { OS: "ios" },
    AccessibilityInfo: {
      isReduceTransparencyEnabled: async () => true,
      isDarkerSystemColorsEnabled: async () => true,
      isHighTextContrastEnabled: async () => true,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: vi.fn(),
    },
    View: ({
      children,
      style,
      className,
      testID,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      testID?: string;
      accessible?: boolean;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityViewIsModal?: boolean;
      accessibilityElementsHidden?: boolean;
      importantForAccessibility?: string;
      pointerEvents?: string;
      collapsable?: boolean;
      onLayout?: unknown;
      onStartShouldSetResponder?: unknown;
      onResponderRelease?: unknown;
    }) => (
      <div
        data-testid={testID}
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        {...a11y(rest)}
      >
        {children}
      </div>
    ),
    ScrollView: ({ children }: { children?: ReactNode; ref?: unknown }) => (
      <div data-scroll="true">{children}</div>
    ),
    ActivityIndicator: ({ accessibilityLabel }: { accessibilityLabel?: string }) => (
      <div role="progressbar" aria-label={accessibilityLabel} />
    ),
    Pressable: ({
      children,
      style,
      className,
      testID,
      disabled,
      onPress,
      onFocus,
      onBlur,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      testID?: string;
      disabled?: boolean;
      onPress?: () => void;
      onFocus?: () => void;
      onBlur?: () => void;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityValue?: { text?: string };
      accessibilityState?: {
        disabled?: boolean;
        selected?: boolean;
        checked?: boolean;
        expanded?: boolean;
        busy?: boolean;
      };
      accessibilityHint?: string;
    }) => (
      <button
        data-testid={testID}
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
        {...a11y({ ...rest, disabled })}
      >
        {children}
      </button>
    ),
  };
});
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: () => <span data-symbol="" />,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({
    children,
    numberOfLines,
    accessibilityRole,
    accessibilityLiveRegion,
  }: {
    children?: ReactNode;
    numberOfLines?: number;
    accessibilityRole?: string;
    accessibilityLiveRegion?: "off" | "polite" | "assertive";
  }) => (
    <span
      role={accessibilityRole}
      aria-live={accessibilityLiveRegion}
      data-number-of-lines={numberOfLines}
    >
      {children}
    </span>
  ),
}));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    className,
    testID,
    role,
    accessibilityLabel,
    onAccessibilityEscape,
  }: {
    children?: ReactNode;
    style?: unknown;
    className?: string;
    testID?: string;
    role?: string;
    accessibilityLabel?: string;
    onAccessibilityEscape?: () => void;
    accessibilityElementsHidden?: boolean;
    importantForAccessibility?: string;
    pointerEvents?: string;
    opaque?: boolean;
  }) => (
    <div
      role={role}
      aria-label={accessibilityLabel}
      data-class={className}
      data-style={JSON.stringify(style ?? null)}
      onKeyDown={(event) => {
        if (event.key === "Escape") onAccessibilityEscape?.();
      }}
    >
      {children}
    </div>
  ),
}));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children?: ReactNode }) => <>{children}</>,
}));
vi.mock("../../components/ui/RowPressable", () => ({
  RowPressable: ({
    children,
    accessibilityRole,
    accessibilityLabel,
    accessibilityHint,
    accessibilityState,
    disabled,
    onPress,
    className,
    style,
  }: {
    children?: ReactNode;
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityHint?: string;
    accessibilityState?: { disabled?: boolean; selected?: boolean; checked?: boolean };
    disabled?: boolean;
    onPress?: () => void;
    className?: string;
    style?: unknown;
    ref?: unknown;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-description={accessibilityHint}
      aria-selected={accessibilityState?.selected}
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      data-class={className}
      data-style={JSON.stringify(style ?? null)}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children, title }: { children?: ReactNode; title?: string }) => (
    <section role="dialog" aria-label={typeof title === "string" ? title : undefined}>
      {children}
    </section>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ iconSize: 24, buttonSize: 48 }),
}));

import type { Sources, WindowOffer } from "../../../modules/appshare-mirror/src/index.ts";
import { MirrorDuoRail, MirrorKeyStrip, MirrorMenuChoiceRow, MirrorMenuPanel, MirrorMenuRow } from "./MirrorChromeSurface";
import { MirrorControlCapsule, MirrorControlHandle } from "./MirrorControlCapsule";
import { MirrorDisplayPopover } from "./MirrorDisplayPopover";
import { MirrorSpacesRow } from "./MirrorSpacesRow";

function setup() {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const buttons = () => [...container.querySelectorAll<HTMLButtonElement>("button")];
  return {
    container,
    buttons,
    button(label: string) {
      const found = buttons().find((entry) => entry.getAttribute("aria-label") === label);
      if (!found) throw new Error(`no button labelled "${label}"`);
      return found;
    },
    async mount(node: ReactNode) {
      await act(async () => root.render(node));
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
  };
}

const railActions = {
  displayName: "Studio Display",
  displayDisabled: false,
  onOpenDisplay: () => {},
  onDisconnect: () => {},
  onHelp: () => {},
  onOverflow: () => {},
  helpVisible: true,
};

test("rail items each carry a name, a button role and a state", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorDuoRail
        {...railActions}
        rect={{ x: 836, y: 72, width: 56, height: 274 }}
        keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
      />,
    );
    for (const button of screen.buttons()) {
      expect(button.getAttribute("role")).toBe("button");
      expect(button.getAttribute("aria-label")).toBeTruthy();
    }
    // The display button reads its value after its name; it never drops it.
    const display = screen.button("Open display options");
    expect(display.getAttribute("aria-valuetext")).toBe("Studio Display");
    expect(display.getAttribute("aria-disabled")).toBe("false");
    // A refused keyboard toggle still states that it is disabled.
    expect(screen.button("Show keyboard").getAttribute("aria-disabled")).toBe("true");
  } finally {
    await screen.dispose();
  }
});

test("menu rows name their value, hint at submenus and group choices as radios", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuRow
          icon="desktopcomputer"
          title="Display"
          value="Studio"
          chevron
          onPress={() => {}}
        />
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
        <MirrorMenuRow icon="keyboard" title="Locked" disabled onPress={() => {}} />
        <MirrorMenuChoiceRow
          icon="timer"
          title="Frame rate"
          choices={[
            { value: "auto", label: "Auto" },
            { value: "60", label: "60 fps" },
          ]}
          selected="auto"
          onSelect={() => {}}
        />
      </MirrorMenuPanel>,
    );
    // The panel owns the reading order under its own name.
    expect(screen.container.querySelector('[role="menu"]')?.getAttribute("aria-label")).toBe(
      "More options",
    );
    const display = screen.button("Display");
    expect(display.getAttribute("role")).toBe("menuitem");
    expect(display.getAttribute("aria-valuetext")).toBe("Studio");
    expect(display.getAttribute("aria-description")).toBe("Opens submenu");
    expect(screen.button("Keys").getAttribute("aria-checked")).toBe("true");
    expect(screen.button("Locked").getAttribute("aria-disabled")).toBe("true");
    // The choice pill is one radiogroup; every option reads on its own.
    const group = screen.container.querySelector('[role="radiogroup"]')!;
    expect(group.getAttribute("aria-label")).toBe("Frame rate");
    const radios = [...group.querySelectorAll<HTMLButtonElement>('button[role="radio"]')];
    expect(radios.map((radio) => radio.getAttribute("aria-label"))).toEqual(["Auto", "60 fps"]);
    expect(radios[0]!.getAttribute("aria-checked")).toBe("true");
    // Bounded: every row stays inside the panel scroll, at any height.
    const scroller = screen.container.querySelector("[data-scroll]")!;
    for (const row of screen.buttons()) expect(scroller.contains(row)).toBe(true);
  } finally {
    await screen.dispose();
  }
});

test("key strip names every key on its own and states latches and refusals", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled={false}
        onPress={() => {}}
        onHide={() => {}}
        hideLabel="Hide keyboard"
        hideIcon="keyboard"
      />,
    );
    expect(screen.container.querySelector('[role="toolbar"][aria-label="Key row"]')).not.toBeNull();
    // Latch Command: the shortcut letters appear, each named for its letter.
    await act(async () => screen.button("Command key").click());
    expect(screen.button("Letter C key")).not.toBeNull();
    expect(screen.button("Letter Z key")).not.toBeNull();
    expect(screen.button("Space key")).not.toBeNull();
    // Function keys read as F1 through F12, never twelve bare "Function key"s.
    for (let n = 1; n <= 12; n++) expect(screen.button(`F${n} key`)).not.toBeNull();
    // No two keys share a name: every press target is distinguishable.
    const labels = screen.buttons().map((button) => button.getAttribute("aria-label")!);
    expect(new Set(labels).size).toBe(labels.length);
    expect(screen.button("Command key").getAttribute("aria-selected")).toBe("true");
    expect(screen.button("Paste from clipboard").getAttribute("aria-disabled")).toBe("true");
  } finally {
    await screen.dispose();
  }
});

const pickerSources: Sources = {
  screen: {
    offered: true,
    canControl: false,
    displays: [{ id: "a", name: "Studio" }],
  },
  window: { offered: false },
  siblings: [],
};

function pickerProps(overrides: Partial<Parameters<typeof MirrorDisplayPopover>[0]> = {}) {
  return {
    cardStyle: {},
    sources: pickerSources,
    windowEpoch: 1,
    getWindowEpoch: () => 1,
    currentDisplayId: "a",
    rememberedDisplayId: undefined,
    currentWindowLabel: null,
    unavailableNotice: null,
    disabled: false,
    liveOffer: undefined,
    onShareScreen: () => {},
    onRequestWindow: null,
    onShareWindowId: () => {},
    onShareWindowChoice: () => {},
    requestWindowChoices: async (): Promise<WindowOffer> => ({
      offerId: "fixture-offer",
      phase: "ready",
      catalog: "running",
      choices: [],
      page: 0,
      pageCount: 1,
    }),
    isOpeningLive: () => true,
    onClose: () => {},
    ...overrides,
  };
}

test("display picker headers, names its rows and announces a stale pick", async () => {
  const screen = setup();
  const onShareWindowChoice = vi.fn();
  try {
    const liveOffer: WindowOffer = {
      offerId: "fixture-offer",
      phase: "ready",
      catalog: "running",
      choices: [{ id: "c1", app: "Editor", title: "Draft", kind: "window" }],
      page: 0,
      pageCount: 1,
    };
    await screen.mount(
      <MirrorDisplayPopover
        {...pickerProps({
          liveOffer,
          onShareWindowChoice,
          // A superseded offer refuses with an honest, announced notice.
          getWindowEpoch: () => 2,
        })}
      />,
    );
    const headers = [...screen.container.querySelectorAll('[role="header"]')].map(
      (node) => node.textContent,
    );
    expect(headers).toContain("Display");
    expect(headers).toContain("Screens");
    expect(headers).toContain("Window");
    expect(screen.button("Close display options").getAttribute("role")).toBe("button");
    const studio = screen.button("Studio, selected");
    expect(studio.getAttribute("role")).toBe("button");
    expect(studio.getAttribute("aria-selected")).toBe("true");
    await act(async () => screen.button("Share Editor, Draft").click());
    expect(onShareWindowChoice).not.toHaveBeenCalled();
    const notice = screen.container.querySelector('[aria-live="polite"]')!;
    expect(notice.textContent).toContain("The window list changed. Pick again.");
  } finally {
    await screen.dispose();
  }
});

test("spaces chips read as one radio group with the current desktop checked", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorSpacesRow
        spaces={{
          revision: "12345678-1234-1234-1234-1234567890ab",
          current: "2",
          ids: ["1", "2", "3"],
        }}
        canSelect
        ownership="fixture-ownership"
        onSelect={() => ({ outcome: "sent" as const })}
        availableWidth={300}
      />,
    );
    const group = screen.container.querySelector('[role="radiogroup"]')!;
    expect(group.getAttribute("aria-label")).toBe("Spaces");
    const radios = [...group.querySelectorAll<HTMLButtonElement>('button[role="radio"]')];
    expect(radios.map((radio) => radio.getAttribute("aria-label"))).toEqual([
      "Space 1",
      "Space 2, current",
      "Space 3",
    ]);
    expect(radios[1]!.getAttribute("aria-checked")).toBe("true");
    expect(radios[1]!.disabled).toBe(true);
  } finally {
    await screen.dispose();
  }
});

test("the capsule at the largest font scale wraps instead of clipping", async () => {
  const screen = setup();
  const name = "A very long Mac display name that cannot fit beside the chips";
  try {
    await screen.mount(
      <MirrorControlCapsule
        displayName={name}
        macName={null}
        fontScale={2}
        maxWidth={390}
        acting={false}
        disconnecting={false}
        captureToken={() => ({ macId: "fixture-mac", gen: 1, owner: "fixture-owner" })}
        onOpenDisplay={() => {}}
        onDisconnected={() => {}}
        onDisconnectError={() => {}}
        disconnect={async () => null}
        keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
        inputMode={{ mode: "directTouch", pending: false, disabled: true, onSelect: () => {} }}
      />,
    );
    const bar = screen.container.querySelector('[role="toolbar"][aria-label="Mirror controls"]')!;
    // The row wraps past the minimum height instead of overlapping.
    expect(bar.getAttribute("data-class")).toContain("flex-wrap");
    // At AX sizes the name drops to an icon: nothing clips, nothing overlaps.
    expect(bar.textContent).not.toContain(name);
    // The state words stay: Disconnect, keyboard and input mode keep labels.
    expect(screen.button("Disconnect from this Mac")).not.toBeNull();
    expect(screen.button("Show keyboard").getAttribute("aria-disabled")).toBe("true");
    expect(screen.button("Input mode").getAttribute("aria-busy")).toBe("false");
  } finally {
    await screen.dispose();
  }
});

test("the tucked handle wraps its label instead of truncating it", async () => {
  const screen = setup();
  try {
    await screen.mount(<MirrorControlHandle onShow={() => {}} />);
    const handle = screen.button("Show controls");
    expect(handle.getAttribute("role")).toBe("button");
    // No line cap anywhere in the handle: the label wraps instead of clipping.
    expect(handle.querySelector("[data-number-of-lines]")).toBeNull();
  } finally {
    await screen.dispose();
  }
});
