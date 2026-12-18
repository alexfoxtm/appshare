/**
 * The Android rail's TalkBack contract: every rail item (X, Display, Direct Touch, Help, More,
 * Keyboard) exposes a name, role and selected/disabled/expanded state, the rail reads as one
 * toolbar in order, menu rows announce title + current value and decorative icons stay out of
 * the tree. The 48 dp size pins only run under T3_MOBILE_TEST_PLATFORM=android.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, test, vi } from "vite-plus/test";

const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

const native = vi.hoisted(() => ({
  OS: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as "ios" | "android",
}));

vi.mock("./MirrorOverflowSurface", async () => {
  const { MirrorDismissLayer } = await import("./MirrorChromeSurface");
  return {
    MirrorOverflowSurface: (props: {
      readonly sheet: boolean;
      readonly onDismiss: () => void;
      readonly children?: import("react").ReactNode;
    }) =>
      props.sheet ? (
        <div data-testid="mirror-more-sheet">{props.children}</div>
      ) : (
        <>
          <MirrorDismissLayer testID="mirror-menu-scrim" onDismiss={props.onDismiss} />
          {props.children}
        </>
      ),
  };
});
vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));

/** RoundButton shrinks through Animated.timing; these cases assert the tree, never a press. */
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

vi.mock("react-native", () => {
  const a11yState = (state?: {
    disabled?: boolean;
    selected?: boolean;
    checked?: boolean;
    expanded?: boolean;
  }) => ({
    "aria-disabled": state?.disabled,
    "aria-selected": state?.selected,
    "aria-checked": state?.checked,
    "aria-expanded": state?.expanded,
  });
  const hidden = (props: {
    accessible?: boolean;
    accessibilityElementsHidden?: boolean;
    importantForAccessibility?: string;
  }) =>
    props.accessible === false ||
    props.accessibilityElementsHidden === true ||
    props.importantForAccessibility === "no-hide-descendants" ||
    props.importantForAccessibility === "no";
  return {
    Platform: native,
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
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessible?: boolean;
      accessibilityElementsHidden?: boolean;
      importantForAccessibility?: string;
    }) => (
      <div
        data-testid={testID}
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        role={rest.accessibilityRole}
        aria-label={rest.accessibilityLabel}
        data-a11y-hidden={hidden(rest) ? "true" : undefined}
      >
        {children}
      </div>
    ),
    ScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
    ActivityIndicator: () => null,
    BackHandler: {
      addEventListener: () => ({ remove: () => {} }),
    },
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
    Pressable: ({
      children,
      style,
      className,
      disabled,
      onPress,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      disabled?: boolean;
      onPress?: () => void;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityState?: {
        disabled?: boolean;
        selected?: boolean;
        checked?: boolean;
        expanded?: boolean;
      };
      accessibilityValue?: { text?: string };
    }) => (
      <button
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        role={rest.accessibilityRole}
        aria-label={rest.accessibilityLabel}
        aria-valuetext={rest.accessibilityValue?.text}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
        {...a11yState(rest.accessibilityState)}
      >
        {children}
      </button>
    ),
  };
});
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string | { ios: string; android: string } }) => (
    <span data-symbol={typeof name === "string" ? name : `${name.ios}|${name.android}`} />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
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

import { MirrorTopBar } from "./MirrorChromeSurface";
import { MirrorOverflowMenu } from "./MirrorOverflowMenu";

const noop = () => {};

async function render(node: ReactNode) {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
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
      const found = container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`);
      if (!found) throw new Error(`Missing button "${label}"`);
      return found;
    },
    toolbar() {
      const toolbar = container.querySelector('[role="toolbar"]');
      if (!toolbar) throw new Error("The rail toolbar was not rendered");
      return toolbar;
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

function topBar(extra: Record<string, unknown> = {}) {
  return (
    <MirrorTopBar
      {...railActions}
      rect={{ x: 0, y: 0, width: 412, height: 56 }}
      keyboard={fullKeyboard}
      inputMode={fullInputMode}
      {...extra}
    />
  );
}

test("the landscape bar reads as one Toolbar region with every item named", async () => {
  const view = await render(topBar());
  try {
    // The bar is one named region owning its items, so VoiceOver and TalkBack
    // reach every control in bar order instead of loose buttons on the picture.
    const toolbar = view.toolbar();
    expect(toolbar.getAttribute("aria-label")).toBe("Toolbar");
    expect(view.labels()).toEqual([
      "Disconnect",
      "Open display options",
      "Switch to Trackpad",
      "Show keyboard",
      "Gestures and help",
      "More options",
    ]);
    for (const button of view.buttons()) {
      const name = button.getAttribute("aria-label") ?? "";
      expect(button.getAttribute("role"), name).toBe("button");
      // Every item states disabled explicitly; a missing state is a gap.
      expect(button.hasAttribute("aria-disabled"), name).toBe(true);
    }
  } finally {
    await view.dispose();
  }
});

test("the bar keeps one Toolbar region and no item is announced twice", async () => {
  const view = await render(topBar());
  try {
    // One region, not one per item: the buttons stay inside it.
    const toolbars = view.container.querySelectorAll('[role="toolbar"]');
    expect(toolbars).toHaveLength(1);
    const toolbar = toolbars[0]!;
    for (const button of view.buttons()) {
      expect(toolbar.contains(button)).toBe(true);
      // Each item keeps its own name; none inherits the region's.
      expect(button.getAttribute("aria-label")).not.toBe("Toolbar");
      // No wrapper between the item and the region adds a second label.
      for (let node = button.parentElement; node && node !== toolbar; node = node.parentElement) {
        expect(node.getAttribute("aria-label")).toBeNull();
      }
    }
    // The More trigger stands for the Menus button: its own label only.
    const more = view.button("More options");
    expect(more.getAttribute("aria-label")).toBe("More options");
    expect(more.closest("[aria-label]")).toBe(more);
  } finally {
    await view.dispose();
  }
});

test("the rail states selected, disabled and expanded for every item", async () => {
  const view = await render(
    topBar({
      displayDisabled: true,
      keyboard: { checked: true, disabled: false, onToggle: noop },
      inputMode: { mode: "touchpad" as const, disabled: true, onSelect: noop },
      displayOpen: true,
      helpOpen: false,
      overflowOpen: true,
    }),
  );
  try {
    // Display announces its current value after its title, and reads expanded
    // while its popover is drawn; disabled stays explicit.
    const display = view.button("Open display options");
    expect(display.getAttribute("aria-valuetext")).toBe("Studio Display");
    expect(display.getAttribute("aria-disabled")).toBe("true");
    expect(display.getAttribute("aria-expanded")).toBe("true");
    // The active Keyboard toggle reads selected; the trackpad-mode input
    // switch reads selected but disabled without a grant.
    expect(view.button("Hide keyboard").getAttribute("aria-selected")).toBe("true");
    const input = view.button("Switch to Direct Touch");
    expect(input.getAttribute("aria-selected")).toBe("true");
    expect(input.getAttribute("aria-disabled")).toBe("true");
    // Help and More read the panels they own.
    expect(view.button("Gestures and help").getAttribute("aria-expanded")).toBe("false");
    expect(view.button("More options").getAttribute("aria-expanded")).toBe("true");
  } finally {
    await view.dispose();
  }
});

test("collapsed triggers read collapsed, not missing", async () => {
  const view = await render(topBar({ displayOpen: false, helpOpen: false, overflowOpen: false }));
  try {
    expect(view.button("Open display options").getAttribute("aria-expanded")).toBe("false");
    expect(view.button("More options").getAttribute("aria-expanded")).toBe("false");
    expect(view.button("Gestures and help").getAttribute("aria-expanded")).toBe("false");
  } finally {
    await view.dispose();
  }
});

it.skipIf(!isAndroid)("every rail target is at least 48 dp on Android", async () => {
  const view = await render(topBar());
  try {
    for (const button of view.buttons()) {
      const label = button.getAttribute("aria-label") ?? "";
      const cls = button.getAttribute("data-class") ?? "";
      const meets =
        cls.includes("android:size-12") ||
        cls.includes("android:h-12") ||
        (cls.includes("android:min-h-[48px]") && cls.includes("android:min-w-[48px]"));
      expect(meets, label).toBe(true);
    }
  } finally {
    await view.dispose();
  }
});

test("the anchored menu rows announce title plus current value", async () => {
  const view = await render(
    <MirrorOverflowMenu
      rect={{ x: 98, y: 120, width: 280, height: 440 }}
      page="root"
      onPage={noop}
      onClose={noop}
      onEscape={noop}
      input={{ mode: "directTouch", enabled: true, onChange: noop }}
      scaling={{
        mode: "fit",
        fitLabel: "Fit screen",
        fillDisabled: false,
        enabled: true,
        onSelect: noop,
      }}
      quality={null}
      frameRate={null}
      keys={{ open: false, available: true, onToggle: noop }}
      spaces={null}
      split={{ value: true, onChange: noop }}
      help={noop}
    />,
  );
  try {
    const value = (label: string) =>
      view.container
        .querySelector(`button[role="menuitem"][aria-label="${label}"]`)
        ?.getAttribute("aria-valuetext");
    expect(
      view.container
        .querySelector('[role="radiogroup"][aria-label="Scaling"] [aria-checked="true"]')
        ?.getAttribute("aria-label"),
    ).toBe("Fit screen");
    expect(value("Keys")).toBe("Off");
    expect(value("Split at fold")).toBe("On");
    // The Input choice pledges its pick inside the group, not on a row.
    const group = view.container.querySelector('[role="radiogroup"][aria-label="Input"]');
    expect(group).not.toBeNull();
    const picked = [...group!.querySelectorAll('button[role="radio"]')]
      .filter((segment) => segment.getAttribute("aria-checked") === "true")
      .map((segment) => segment.getAttribute("aria-label"));
    expect(picked).toEqual(["Direct Touch"]);
    // Every row keeps the 48 target on both platforms.
    for (const row of view.container.querySelectorAll('[role="menuitem"]')) {
      expect(row.getAttribute("data-class") ?? "").toContain("min-h-[48px]");
    }
  } finally {
    await view.dispose();
  }
});

test("decorative rail and menu icons stay out of the accessibility tree", async () => {
  const view = await render(
    <>
      {topBar()}
      <MirrorOverflowMenu
        rect={{ x: 98, y: 120, width: 280, height: 440 }}
        page="root"
        onPage={noop}
        onClose={noop}
        onEscape={noop}
        input={{ mode: "directTouch", enabled: true, onChange: noop }}
        scaling={{
          mode: "fit",
          fitLabel: "Fit screen",
          fillDisabled: false,
          enabled: true,
          onSelect: noop,
        }}
        quality={null}
        frameRate={null}
        keys={{ open: true, available: true, onToggle: noop }}
        spaces={null}
        split={{ value: false, onChange: noop }}
        help={noop}
      />
    </>,
  );
  try {
    const icons = [...view.container.querySelectorAll("[data-symbol]")];
    // The rail and menu draw several glyphs; each must hide
    // behind its owning label instead of becoming a TalkBack stop.
    expect(icons.length).toBeGreaterThan(5);
    for (const icon of icons) {
      expect(icon.closest('[data-a11y-hidden="true"]')).not.toBeNull();
    }
  } finally {
    await view.dispose();
  }
});
