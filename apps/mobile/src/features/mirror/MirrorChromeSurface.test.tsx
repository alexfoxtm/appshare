// @vitest-environment jsdom

/**
 * The Neon rail styling contract (spec §3.1, §6.1–§6.2): exact sizes,
 * spacing, radii, tonal colors, icon sizes and state treatments for the top
 * bar, corner buttons, Duo rail, overflow rows and key strip. These are
 * snapshot-like token assertions — the class/style tokens per state — not
 * behavior tests; structure and props stay identical.
 *
 * The app rem is 14 px, so rem-based utilities (size-11, h-9, px-3, …) do not
 * resolve to the spec's pt values. A guard test below fails on any rem-based
 * sizing class in the chrome; numeric geometry comes from captured styles.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

const platform = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";

const native = vi.hoisted(() => ({
  OS: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as
    | "ios"
    | "android",
  reduceMotion: false,
}));

vi.mock("react-native", () => {
  const a11y = (props: {
    accessibilityRole?: string;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; checked?: boolean; disabled?: boolean; busy?: boolean; expanded?: boolean };
    disabled?: boolean;
  }) => ({
    role: props.accessibilityRole,
    "aria-label": props.accessibilityLabel,
    "aria-selected": props.accessibilityState?.selected,
    "aria-checked": props.accessibilityState?.checked,
    "aria-disabled": props.accessibilityState?.disabled ?? props.disabled,
    "aria-busy": props.accessibilityState?.busy,
    "aria-expanded": props.accessibilityState?.expanded,
  });
  return {
    Platform: native,
    AccessibilityInfo: {
      isReduceMotionEnabled: async () => native.reduceMotion,
      addEventListener: () => ({ remove() {} }),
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
      accessibilityRole?: string;
      accessibilityLabel?: string;
    }) => (
      <div data-testid={testID} data-class={className} data-style={JSON.stringify(style ?? null)} {...a11y(rest)}>
        {children}
      </div>
    ),
    ScrollView: ({ children, className }: { children?: ReactNode; className?: string }) => (
      <div data-scroll="" data-class={className}>
        {children}
      </div>
    ),
    ActivityIndicator: ({ size, color }: { size?: number; color?: string }) => (
      <span data-busy="" data-size={size} data-color={color} />
    ),
    Pressable: ({
      children,
      style,
      className,
      disabled,
      onPress,
      onFocus,
      onBlur,
      ...rest
    }: {
      children?: ReactNode;
      style?: unknown;
      className?: string;
      disabled?: boolean;
      onPress?: () => void;
      onFocus?: () => void;
      onBlur?: () => void;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityState?: { selected?: boolean; checked?: boolean; disabled?: boolean; expanded?: boolean };
    }) => (
      <button
        data-class={className}
        data-style={JSON.stringify(style ?? null)}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
        onFocus={onFocus}
        onBlur={onBlur}
        {...a11y({ ...rest, disabled })}
      >
        {children}
      </button>
    ),
  };
});
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({
    name,
    size,
    tintColorClassName,
  }: {
    name: string | { ios: string; android: string };
    size?: number;
    tintColorClassName?: string;
  }) => (
    <span
      data-symbol={typeof name === "string" ? name : `${name.ios}|${name.android}`}
      data-size={size}
      data-tint={tintColorClassName}
    />
  ),
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("./MirrorQualitySection", () => ({ MirrorQualitySection: () => null }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({
    children,
    style,
    className,
    testID,
    tintColor,
    fallbackColor,
    colorScheme,
  }: {
    children?: ReactNode;
    style?: unknown;
    className?: string;
    testID?: string;
    tintColor?: string;
    fallbackColor?: string;
    colorScheme?: string;
  }) => (
    <div
      data-glass=""
      data-testid={testID}
      data-class={className}
      data-style={JSON.stringify(style ?? null)}
      data-tint={tintColor}
      data-fallback={fallbackColor}
      data-scheme={colorScheme}
    >
      {children}
    </div>
  ),
}));

import {
  MirrorCornerButtons,
  MirrorDuoRail,
  MirrorHelpPopover,
  MirrorKeyStrip,
  MirrorMenuPanel,
  MirrorMenuRow,
  MirrorTopBar,
} from "./MirrorChromeSurface";
import { MirrorOverflowMenu } from "./MirrorOverflowMenu";

const iconSize = platform === "android" ? 22 : 18;
const destructiveTint = platform === "ios" ? "accent-[#FF6961]" : "accent-[#FF8A8D]";
const activeFill = platform === "ios" ? "bg-[#0A84FF]" : "bg-[#346BF1]";
const disabledTint = platform === "ios" ? "accent-[#8E8E93]" : "accent-[#818181]";
const barInset = platform === "ios" ? "px-[16px]" : "px-[12px]";
const menuIconSize = platform === "android" ? 20 : 16;
const pressScale = platform === "ios" ? "active:scale-[0.96]" : "active:scale-[0.95]";
const CHROME_TINT = "accent-[#838383]";

function setup() {
  native.OS = platform;
  native.reduceMotion = false;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  // Attached: jsdom only fires focus events on nodes in the document.
  document.body.appendChild(container);
  const root = createRoot(container);
  return {
    async mount(node: ReactNode) {
      await act(async () => {
        root.render(node);
      });
      // Let the reduce-motion read settle so animated classes are asserted.
      await act(async () => {});
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
    styleOf(element: Element | null | undefined) {
      if (!element) throw new Error("Expected an element with captured style");
      return JSON.parse(element.getAttribute("data-style") ?? "null") as Record<string, number>;
    },
    cls(element: Element | null | undefined) {
      if (!element) throw new Error("Expected an element with captured classes");
      return element.getAttribute("data-class") ?? "";
    },
    button(label: string) {
      const found = container.querySelector(`button[aria-label="${label}"]`);
      if (!found) throw new Error(`Missing button "${label}"`);
      return found as HTMLButtonElement;
    },
    container,
  };
}

const actions = {
  displayName: "Studio Display (2)",
  displayDisabled: false,
  onOpenDisplay: () => {},
  onDisconnect: () => {},
  onHelp: () => {},
  onOverflow: () => {},
  helpVisible: true,
};

/** No rem-based sizing class may leak into the chrome (rem is 14 px). */
function allClasses(screen: ReturnType<typeof setup>) {
  return [...screen.container.querySelectorAll("[data-class]")].map(
    (element) => element.getAttribute("data-class") ?? "",
  );
}
const REM_SIZING =
  /(^| )(size-\d+|h-\d+|w-\d+|min-h-\d+|min-w-\d+|px-\d+|py-\d+|p-\d+|pt-\d+|pb-\d+|gap-\d+|mt-\d+|mb-\d+|ml-\d+|mr-\d+|mx-\d+|my-\d+|rounded-\d*xl|text-(xs|sm|base|lg|xl)|top-\d+|left-\d+|right-\d+|bottom-\d+)( |$)/;

test("the top bar pins one line of tonal round targets with the exact chrome tokens", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const bar = screen.container.querySelector('[data-testid="mirror-chrome"]')!;
    expect(screen.styleOf(bar)).toMatchObject({ left: 0, top: 28, width: 390, height: 56 });
    // One line: 4 pt chrome gap, 12 pt Android / 16 pt iOS edge inset.
    expect(screen.cls(bar)).toContain("flex-row");
    expect(screen.cls(bar)).toContain("gap-[4px]");
    expect(screen.cls(bar)).toContain(barInset);

    // X: secondary-destructive tonal rose, never a solid red slab.
    const exit = screen.button("Disconnect");
    if (platform === "android") {
      expect(screen.cls(exit)).toContain("rounded-full");
      expect(screen.cls(exit)).toContain("h-[44px]");
      expect(screen.cls(exit)).toContain("android:h-[48px]");
      expect(screen.cls(exit)).toContain("bg-[#2B1517]");
      expect(screen.cls(exit)).toContain("active:bg-[#421B1F]");
      expect(screen.cls(exit)).not.toContain("bg-danger");
      expect(screen.cls(exit)).not.toContain("bg-[#222326]");
    } else {
      // iOS draws the native glass circle with the translucent rose tint.
      const glass = exit.parentElement!;
      expect(glass.hasAttribute("data-glass")).toBe(true);
      expect(glass.getAttribute("data-scheme")).toBe("dark");
      expect(screen.styleOf(glass)).toMatchObject({ borderRadius: 24, width: 44, height: 44 });
      expect(glass.getAttribute("data-tint")).toBe("rgba(255,69,58,0.16)");
      expect(screen.cls(exit)).toContain("flex-1");
      // The pressable stretches across the whole circle, not just the icon.
      expect(screen.cls(exit)).toContain("self-stretch");
      expect(screen.styleOf(exit)).toMatchObject({ flex: 1, alignSelf: "stretch" });
    }
    const exitIcon = exit.querySelector("[data-symbol]")!;
    expect(exitIcon.getAttribute("data-size")).toBe(String(iconSize));
    expect(exitIcon.getAttribute("data-tint")).toBe(destructiveTint);

    // Display title: transparent at rest, tonal avatar, one 15 pt line.
    const title = screen.button("Open display options");
    expect(title.getAttribute("aria-expanded")).toBe("false");
    expect(screen.cls(title)).toContain("h-[44px]");
    expect(screen.cls(title)).toContain("active:bg-[#1F2024]");
    expect(screen.cls(title)).not.toMatch(/(^| )bg-secondary( |$)/);
    expect(title.textContent).toContain("Studio Display (2)");
    const avatar = title.querySelector("[data-class]")!;
    if (platform === "ios") {
      expect(avatar.hasAttribute("data-glass")).toBe(true);
      expect(screen.styleOf(avatar)).toMatchObject({ borderRadius: 14, width: 28, height: 28 });
    } else {
      expect(screen.cls(avatar)).toContain("bg-[#282A2E]");
      expect(screen.cls(avatar)).toContain("h-[28px]");
      expect(screen.cls(avatar)).toContain("w-[28px]");
    }

    // Rest overflow: the same tonal circle and the pinned light icon tone.
    const overflow = screen.button("More options");
    if (platform === "android") {
      expect(screen.cls(overflow)).toContain("rounded-full");
      expect(screen.cls(overflow)).toContain("bg-[#222326]");
    } else {
      expect(overflow.parentElement!.hasAttribute("data-glass")).toBe(true);
    }
    const overflowIcon = overflow.querySelector("[data-symbol]")!;
    expect(overflowIcon.getAttribute("data-size")).toBe(String(iconSize));
    expect(overflowIcon.getAttribute("data-tint")).toBe("accent-[#F5F5F5]");

    // Every enabled button lifts on press (iOS 0.96, Android 0.95).
    for (const label of ["Disconnect", "More options"]) {
      expect(screen.cls(screen.button(label))).toContain(pressScale);
    }
  } finally {
    await screen.dispose();
  }
});

test("the bar keeps persistent open-state styling while a surface is open", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        displayOpen
        helpOpen
        overflowOpen
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const title = screen.button("Open display options");
    expect(title.getAttribute("aria-expanded")).toBe("true");
    expect(screen.cls(title)).toContain("bg-[#1F2024]");
    const help = screen.button("Gestures and help");
    const overflow = screen.button("More options");
    for (const open of [help, overflow]) {
      if (platform === "android") {
        expect(screen.cls(open)).toContain("rounded-[16px]");
        expect(screen.cls(open)).toContain(activeFill);
      } else {
        expect(screen.cls(open)).toContain(activeFill);
      }
      expect(open.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
        "accent-[#FFFFFF]",
      );
    }
  } finally {
    await screen.dispose();
  }
});

test("an active keyboard toggle morphs to the platform squircle fill", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: true, disabled: false, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Hide keyboard");
    expect(keyboard.getAttribute("aria-selected")).toBe("true");
    if (platform === "android") {
      expect(screen.cls(keyboard)).toContain("rounded-[16px]");
      expect(screen.cls(keyboard)).toContain(activeFill);
    } else {
      expect(screen.cls(keyboard)).toContain(activeFill);
      expect(keyboard.parentElement!.hasAttribute("data-glass")).toBe(true);
    }
    expect(keyboard.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
      "accent-[#FFFFFF]",
    );
  } finally {
    await screen.dispose();
  }
});

test("a disabled chrome button washes out with no press feedback", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Show keyboard");
    expect(keyboard.getAttribute("aria-disabled")).toBe("true");
    expect(screen.cls(keyboard)).toContain("opacity-[0.38]");
    expect(screen.cls(keyboard)).not.toContain(pressScale);
    expect(screen.cls(keyboard)).not.toContain("active:rounded-[16px]");
    expect(keyboard.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(disabledTint);
    if (platform === "android") {
      expect(screen.cls(keyboard)).toContain("bg-white/[0.06]");
    }
  } finally {
    await screen.dispose();
  }
});

test("reduce motion leaves tint-only feedback: no scale, morph or depth change", async () => {
  native.reduceMotion = false;
  const screen = setup();
  native.reduceMotion = true;
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    for (const label of ["Disconnect", "More options"]) {
      const cls = screen.cls(screen.button(label));
      expect(cls).not.toContain("active:scale-[0.95]");
      expect(cls).not.toContain("active:scale-[0.96]");
      expect(cls).not.toContain("active:rounded-[16px]");
      expect(cls).toContain("active:opacity-70");
    }
  } finally {
    await screen.dispose();
  }
});

test("keyboard focus paints the chrome focus ring with resolved numbers", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorTopBar
        {...actions}
        rect={{ x: 0, y: 28, width: 390, height: 56 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const overflow = screen.button("More options");
    act(() => overflow.focus());
    if (platform === "android") {
      expect(screen.styleOf(overflow)).toMatchObject({
        borderWidth: 2,
        borderColor: "#346BF1",
      });
    } else {
      // The ring rides the glass circle with 2 pt width so the shape holds.
      expect(screen.styleOf(overflow.parentElement!)).toMatchObject({ borderRadius: 24 });
      expect(screen.cls(overflow.parentElement!)).toContain("border-2");
      expect(screen.cls(overflow.parentElement!)).toContain("border-[#346BF1]");
    }
  } finally {
    await screen.dispose();
  }
});

test("the Duo rail is the slim dark capsule under the status pill, in rail order", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorDuoRail
        {...actions}
        rect={{ x: 836, y: 72, width: 56, height: 258 }}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const rail = screen.container.querySelector('[data-testid="mirror-chrome"]')!;
    expect(rail.hasAttribute("data-glass")).toBe(true);
    // Theme-independent dark recipe on the container.
    expect(rail.getAttribute("data-scheme")).toBe("dark");
    expect(rail.getAttribute("data-tint")).toBe("rgba(23,23,25,0.5)");
    expect(screen.styleOf(rail)).toMatchObject({
      width: 56,
      borderRadius: 28,
      maxHeight: 258,
    });
    // 6 pt padding around the 44 pt targets inside the 56 pt capsule.
    expect(screen.cls(rail)).toContain("px-[6px]");
    expect(screen.cls(rail)).toContain("py-[6px]");
    // The stack scrolls inside the clamped capsule so nothing clips silently.
    const scroller = rail.querySelector("[data-scroll]");
    expect(scroller).not.toBeNull();
    expect(screen.cls(scroller!)).toContain("flex-1");
    const labels = [...rail.querySelectorAll("button")].map((b) => b.getAttribute("aria-label"));
    expect(labels).toEqual([
      "Disconnect",
      "Open display options",
      "More options",
      "Gestures and help",
      "Show keyboard",
    ]);
    const exit = rail.querySelector('button[aria-label="Disconnect"]')!;
    expect(exit.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(destructiveTint);
    // Hairline separators, not theme borders.
    const dividers = [...rail.querySelectorAll('[data-class*="h-px"]')];
    expect(dividers.length).toBeGreaterThan(0);
    for (const divider of dividers) {
      expect(divider.getAttribute("data-class")).toContain("bg-white/[0.12]");
    }
  } finally {
    await screen.dispose();
  }
});

test("corner buttons draw keyboard only until a clipboard capability exists", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorCornerButtons
        keyboardRect={{ x: 334, y: 740, width: 48, height: 48 }}
        clipboardRect={null}
        keyboard={{ checked: false, disabled: false, onToggle: () => {} }}
      />,
    );
    const keyboard = screen.button("Show keyboard");
    // On iOS the glass circle wraps the pressable; the rect sits one level up.
    const positioned =
      platform === "ios" ? keyboard.parentElement!.parentElement! : keyboard.parentElement!;
    expect(screen.styleOf(positioned)).toMatchObject({ left: 334, top: 740 });
    if (platform === "android") {
      expect(screen.cls(keyboard)).toContain("bg-[#222326]");
    }
    expect(screen.container.querySelector('button[aria-label="Send clipboard"]')).toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("the overflow panel is the dark M3 surface with a scroll container", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel
        rect={{ x: 98, y: 92, width: 280, height: 300 }}
        title="Scaling"
        onBack={() => {}}
      >
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
      </MirrorMenuPanel>,
    );
    const panel = screen.container.querySelector('[role="menu"]')!;
    expect(screen.cls(panel)).toContain("rounded-[20px]");
    expect(screen.cls(panel)).toContain("bg-[#1C1D20]");
    expect(screen.cls(panel)).toContain("border-white/[0.08]");
    expect(screen.styleOf(panel).elevation).toBe(6);
    expect(screen.cls(screen.button("Back"))).toContain("min-h-[48px]");
    // Long submenus scroll inside the bounded panel instead of clipping.
    const scroller = panel.querySelector("[data-scroll]");
    expect(scroller).not.toBeNull();
    expect(scroller!.querySelector('button[aria-label="Keys"]')).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("overflow rows paint rest, selected and disabled per the state matrix", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuRow icon="desktopcomputer" title="Display" value="Studio" chevron onPress={() => {}} />
        <MirrorMenuRow icon="keyboard" title="Keys" value="On" checked onPress={() => {}} />
        <MirrorMenuRow icon="keyboard" title="Locked" disabled onPress={() => {}} />
      </MirrorMenuPanel>,
    );
    const rest = screen.button("Display");
    expect(screen.cls(rest)).toContain("min-h-[48px]");
    expect(screen.cls(rest)).toContain("gap-[12px]");
    expect(screen.cls(rest)).toContain("px-[16px]");
    expect(screen.cls(rest)).not.toContain("bg-[#232B3D]");
    expect(rest.querySelector("[data-symbol]")!.getAttribute("data-size")).toBe(
      String(menuIconSize),
    );
    expect(rest.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(
      CHROME_TINT,
    );
    expect(rest.textContent).toContain("Studio");

    // Selected: 12 pt tonal fill plus the blue checkmark, never a red slab.
    const selected = screen.button("Keys");
    expect(selected.getAttribute("aria-checked")).toBe("true");
    expect(screen.cls(selected)).toContain("bg-[#232B3D]");
    expect(screen.cls(selected)).toContain("rounded-[12px]");
    expect(selected.getAttribute("aria-busy")).not.toBe("true");
    const checks = [...selected.querySelectorAll("[data-symbol]")].map((icon) =>
      icon.getAttribute("data-tint"),
    );
    expect(checks).toContain("accent-[#4B7CF3]");

    // Disabled: the 0.38 wash with no press feedback.
    const locked = screen.button("Locked");
    expect(locked.getAttribute("aria-disabled")).toBe("true");
    expect(screen.cls(locked)).toContain("opacity-[0.38]");
    expect(screen.cls(locked)).not.toContain("active:");
  } finally {
    await screen.dispose();
  }
});

test("a busy row swaps its trailing slot for a 16 pt spinner and refuses presses", async () => {
  const screen = setup();
  const onPress = vi.fn();
  try {
    await screen.mount(
      <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
        <MirrorMenuRow
          icon="slider.horizontal.3"
          title="Quality"
          value="Balanced"
          chevron
          busy
          onPress={onPress}
        />
      </MirrorMenuPanel>,
    );
    const row = screen.button("Quality");
    expect(row.getAttribute("aria-busy")).toBe("true");
    const spinner = row.querySelector("[data-busy]")!;
    expect(spinner.getAttribute("data-size")).toBe("16");
    expect(spinner.getAttribute("data-color")).toBe("#4B7CF3");
    // The in-flight row replaces value, check and chevron — and never fires.
    expect(row.textContent).not.toContain("Balanced");
    expect(row.querySelector('[data-symbol][data-tint="accent-[#4B7CF3]"]')).toBeNull();
    act(() => row.click());
    expect(onPress).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("the key strip is one dark row with a nested 36-high face per key", async () => {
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
    const strip = screen.container.querySelector('[aria-label="Key row"]')!;
    expect(screen.styleOf(strip)).toMatchObject({ top: 748, height: 48 });
    expect(screen.cls(strip)).toContain("px-[8px]");
    expect(screen.cls(strip)).toContain("gap-[4px]");
    if (platform === "android") {
      expect(screen.cls(strip)).toContain("bg-[#141517]");
      expect(screen.cls(strip)).toContain("border-white/[0.08]");
    } else {
      expect(screen.cls(strip)).toContain("bg-[rgba(24,24,26,0.94)]");
      expect(screen.cls(strip)).toContain("border-white/[0.12]");
    }
    const keys = [...strip.querySelectorAll('button[aria-label$="key"]')];
    expect(keys).toHaveLength(7);
    for (const key of keys) {
      // The touch target keeps the 44/48 minimums around the smaller face.
      const buttonCls = screen.cls(key);
      expect(buttonCls).toContain("min-h-[44px]");
      expect(buttonCls).toContain("min-w-[44px]");
      expect(buttonCls).toContain("active:opacity-70");
      const face = key.querySelector("[data-class]")!;
      const faceCls = screen.cls(face);
      expect(faceCls).toContain("h-[36px]");
      expect(faceCls).toContain("min-w-[44px]");
      expect(faceCls).toContain("px-[12px]");
      if (platform === "android") {
        expect(faceCls).toContain("rounded-[12px]");
        expect(faceCls).toContain("bg-[#26272B]");
      } else {
        expect(faceCls).toContain("rounded-[8px]");
        expect(faceCls).toContain("bg-white/[0.14]");
      }
    }
    // The hide action rides the same row, on the same tonal circle.
    const hide = screen.button("Hide keyboard");
    expect(strip.contains(hide)).toBe(true);
    if (platform === "android") {
      expect(screen.cls(hide)).toContain("bg-[#222326]");
    }
  } finally {
    await screen.dispose();
  }
});

test("a disabled strip washes every key to 0.38 without hiding the row", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorKeyStrip
        rect={{ x: 0, y: 748, width: 390, height: 48 }}
        disabled
        onPress={() => {}}
        onHide={() => {}}
        hideLabel="Hide keyboard"
        hideIcon="keyboard"
      />,
    );
    const keys = [...screen.container.querySelectorAll('button[aria-label$="key"]')];
    expect(keys).toHaveLength(7);
    for (const key of keys) {
      expect((key as HTMLButtonElement).disabled).toBe(true);
      expect(screen.cls(key)).toContain("opacity-[0.38]");
    }
  } finally {
    await screen.dispose();
  }
});

test("the help popover is the compact anchored platter with five gesture rows", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorHelpPopover
        anchor={{ x: 300, y: 28, width: 48, height: 48 }}
        mode="directTouch"
        window={{ width: 390, height: 844 }}
        safeArea={{ top: 0, bottom: 0, left: 0, right: 0 }}
        onClose={() => {}}
      />,
    );
    const popover = screen.container.querySelector("[data-class]")!;
    const width = (screen.styleOf(popover).width ?? 0) as number;
    expect(width).toBeLessThanOrEqual(platform === "android" ? 272 : 260);
    expect(screen.cls(popover)).toContain("rounded-[16px]");
    expect(screen.cls(popover)).toContain("bg-[#1C1D20]");
    expect(screen.cls(popover)).toContain("p-[12px]");
    expect(screen.container.textContent).toContain("Direct Touch gestures");
    expect(screen.container.textContent).toContain("Pinch = local zoom (double-tap resets)");
  } finally {
    await screen.dispose();
  }
});

test("the help popover anchors left of a Duo trigger", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <MirrorHelpPopover
        anchor={{ x: 609, y: 200, width: 56, height: 44 }}
        side="left"
        mode="directTouch"
        window={{ width: 673, height: 841 }}
        safeArea={{ top: 32, bottom: 20, left: 0, right: 0 }}
        onClose={() => {}}
      />,
    );
    const popover = screen.container.querySelector("[data-class]")!;
    // 260 pt iOS / 272 dp Android, right edge 8 left of the rail trigger.
    const expectedWidth = platform === "android" ? 272 : 260;
    expect(screen.styleOf(popover).width).toBe(expectedWidth);
    expect(screen.styleOf(popover).left! as number + (expectedWidth as number)).toBe(609 - 8);
    // Vertically aligned with the trigger, never below it over the rail.
    expect(screen.styleOf(popover).top).toBe(200);
  } finally {
    await screen.dispose();
  }
});

test("the Quality row survives without host settings when a frame rate exists", async () => {
  const screen = setup();
  const scaling = {
    mode: "fit" as const,
    fitLabel: "Fit screen",
    fillDisabled: false,
    enabled: true,
    onSelect: () => {},
  };
  const frameRate = { value: 30 as const, disabled: false, onChange: () => {} };
  try {
    // No host settings, but this device still offers frame rates.
    await screen.mount(
      <MirrorOverflowMenu
        rect={{ x: 98, y: 92, width: 280, height: 300 }}
        onClose={() => {}}
        display={{ name: "Studio", onOpen: () => {} }}
        scaling={scaling}
        quality={null}
        frameRate={frameRate}
      />,
    );
    const row = screen.button("Quality");
    expect(row.textContent).toContain("30 fps");
    expect(row.querySelector("[data-symbol]")!.getAttribute("data-tint")).toBe(CHROME_TINT);
  } finally {
    await screen.dispose();
  }
  const bare = setup();
  try {
    // Neither source: no dead row.
    await bare.mount(
      <MirrorOverflowMenu
        rect={{ x: 98, y: 92, width: 280, height: 300 }}
        onClose={() => {}}
        display={{ name: "Studio", onOpen: () => {} }}
        scaling={scaling}
        quality={null}
        frameRate={null}
      />,
    );
    expect(bare.container.querySelector('button[aria-label="Quality"]')).toBeNull();
  } finally {
    await bare.dispose();
  }
});

test("no rem-based sizing class leaks into the chrome", async () => {
  const screen = setup();
  try {
    await screen.mount(
      <>
        <MirrorTopBar
          {...actions}
          rect={{ x: 0, y: 28, width: 390, height: 56 }}
          keyboard={{ checked: true, disabled: false, onToggle: () => {} }}
        />
        <MirrorDuoRail
          {...actions}
          rect={{ x: 836, y: 72, width: 56, height: 258 }}
          keyboard={{ checked: false, disabled: true, onToggle: () => {} }}
        />
        <MirrorMenuPanel rect={{ x: 98, y: 92, width: 280, height: 300 }}>
          <MirrorMenuRow
            icon="keyboard"
            title="Keys"
            value="On"
            checked
            chevron
            busy
            onPress={() => {}}
          />
        </MirrorMenuPanel>
        <MirrorKeyStrip
          rect={{ x: 0, y: 748, width: 390, height: 48 }}
          disabled={false}
          onPress={() => {}}
          onHide={() => {}}
          hideLabel="Hide keyboard"
          hideIcon="keyboard"
        />
        <MirrorHelpPopover
          anchor={{ x: 300, y: 28, width: 48, height: 48 }}
          mode="touchpad"
          window={{ width: 390, height: 844 }}
          safeArea={{ top: 0, bottom: 0, left: 0, right: 0 }}
          onClose={() => {}}
        />
      </>,
    );
    const offenders = allClasses(screen).filter((cls) => REM_SIZING.test(` ${cls} `));
    expect(offenders).toEqual([]);
  } finally {
    await screen.dispose();
  }
});
