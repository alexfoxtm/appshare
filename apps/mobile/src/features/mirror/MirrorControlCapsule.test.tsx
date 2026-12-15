// @vitest-environment jsdom

import { initializeGT } from "gt-react-native/testing";
import { act, type ComponentProps, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import es from "../../i18n/translations/es.json";

const native = vi.hoisted(() => {
  const listeners = new Map<string, (enabled: boolean) => void>();
  const remove = vi.fn((event: string) => listeners.delete(event));
  return {
    platform: { OS: "ios" },
    glassAvailable: true,
    listeners,
    remove,
    accessibility: {
      isReduceTransparencyEnabled: vi.fn<() => Promise<boolean>>(),
      isDarkerSystemColorsEnabled: vi.fn<() => Promise<boolean>>(),
      isHighTextContrastEnabled: vi.fn<() => Promise<boolean>>(),
      addEventListener(event: string, listener: (enabled: boolean) => void) {
        listeners.set(event, listener);
        return { remove: () => remove(event) };
      },
    },
  };
});

vi.mock("react-native", () => ({
  AccessibilityInfo: native.accessibility,
  Platform: native.platform,
  StyleSheet: { absoluteFill: {} },
  View: ({
    children,
    style,
    className,
    accessibilityRole,
    accessibilityLabel,
  }: ComponentProps<typeof import("react-native").View>) => {
    const colors = Object.assign({}, ...[style].flat()) as import("react-native").ViewStyle;
    return (
      <div
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        data-class={className}
        style={{
          backgroundColor:
            typeof colors.backgroundColor === "string" ? colors.backgroundColor : undefined,
          borderColor: typeof colors.borderColor === "string" ? colors.borderColor : undefined,
          overflow: colors.overflow,
          minHeight: colors.minHeight ?? undefined,
          height: colors.height ?? undefined,
        }}
      >
        {children}
      </div>
    );
  },
  Pressable: ({
    accessibilityLabel,
    accessibilityRole,
    accessibilityState,
    accessibilityHint,
    accessibilityValue,
    children,
    className,
    onPress,
    disabled,
  }: {
    accessibilityLabel?: string;
    accessibilityRole?: string;
    accessibilityState?: {
      checked?: boolean;
      disabled?: boolean;
      busy?: boolean;
    };
    accessibilityHint?: string;
    accessibilityValue?: { text?: string };
    children?: ReactNode;
    className?: string;
    onPress?: () => void;
    disabled?: boolean;
  }) => (
    <button
      role={accessibilityRole}
      aria-label={accessibilityLabel}
      aria-checked={accessibilityState?.checked}
      aria-disabled={accessibilityState?.disabled ?? disabled}
      aria-busy={accessibilityState?.busy}
      aria-valuetext={accessibilityValue?.text}
      data-class={className}
      data-hint={accessibilityHint}
      disabled={disabled}
      onClick={disabled ? undefined : onPress}
    >
      {children}
    </button>
  ),
}));
vi.mock("expo-glass-effect", async () => {
  const { View } = await import("react-native");
  return {
    isGlassEffectAPIAvailable: () => native.glassAvailable,
    GlassView: (props: ComponentProps<typeof View>) => (
      <div data-glass="">
        <View {...props} />
      </div>
    ),
  };
});
vi.mock("expo-blur", () => ({ BlurView: () => <div data-blur="" /> }));
vi.mock("uniwind", () => ({ withUniwind: (component: unknown) => component }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/useAndroidControlSizing", () => ({
  useAndroidControlSizing: () => ({ iconSize: 24 }),
}));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    themeAppearance: "light",
    themeVariables: {
      "--color-glass-fallback": "rgba(244, 244, 245, 0.94)",
      "--color-foreground": "#27272a",
    },
  }),
}));

import { MirrorControlCapsule, MirrorControlHandle } from "./MirrorControlCapsule";
import { MirrorZoomSwitch } from "./MirrorZoomSwitch";

function setup(platform: "ios" | "android", glassAvailable = true) {
  native.platform.OS = platform;
  native.glassAvailable = glassAvailable;
  native.remove.mockClear();
  native.accessibility.isReduceTransparencyEnabled.mockReset().mockResolvedValue(false);
  native.accessibility.isDarkerSystemColorsEnabled.mockReset().mockResolvedValue(false);
  native.accessibility.isHighTextContrastEnabled.mockReset().mockResolvedValue(false);
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const noop = () => {};
  return {
    async mount(extra?: Partial<ComponentProps<typeof MirrorControlCapsule>>) {
      await act(async () =>
        root.render(
          <MirrorControlCapsule
            displayName="Display 1"
            macName={null}
            fontScale={1}
            maxWidth={328}
            acting={false}
            disconnecting={false}
            captureToken={() => {
              throw new Error("unexpected ownership capture");
            }}
            onOpenDisplay={noop}
            onDisconnected={noop}
            onDisconnectError={noop}
            disconnect={async () => null}
            {...extra}
          />,
        ),
      );
    },
    async mountHandle(onShow: () => void) {
      await act(async () => root.render(<MirrorControlHandle onShow={onShow} />));
      const handle = container.querySelector<HTMLButtonElement>('button[role="button"]');
      if (!handle) throw new Error("Mirror handle was not rendered as a button");
      return handle;
    },
    async dispose() {
      await act(async () => root.unmount());
      vi.unstubAllGlobals();
    },
    emit(event: string, enabled: boolean) {
      const listener = native.listeners.get(event);
      if (!listener) throw new Error(`Missing listener for ${event}`);
      act(() => listener(enabled));
    },
    material() {
      if (container.querySelector("[data-glass]")) return "glass";
      if (container.querySelector("[data-blur]")) return "blur";
      return "opaque";
    },
    toolbar() {
      const toolbar = container.querySelector<HTMLElement>('[role="toolbar"]');
      if (!toolbar) throw new Error("Mirror toolbar was not rendered");
      return toolbar;
    },
    container,
  };
}

test("the tucked handle uses the same localized action for its text and accessible name", async () => {
  const screen = setup("ios");
  const onShow = vi.fn();
  try {
    initializeGT({ defaultLocale: "en", locale: "es", translations: { es } });
    const handle = await screen.mountHandle(onShow);
    expect(handle.textContent).toBe("Mostrar controles");
    expect(handle.getAttribute("aria-label")).toBe(handle.textContent);
    expect(onShow).not.toHaveBeenCalled();
    act(() => handle.click());
    expect(onShow).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
    initializeGT();
  }
});

test("folds keyboard and zoom into the single toolbar", async () => {
  const screen = setup("ios");
  const onToggle = vi.fn();
  try {
    await screen.mount({
      keyboard: { checked: false, disabled: false, onToggle },
      zoomSlot: <button aria-label="Zoom">Zoom</button>,
    });
    const toolbars = screen.container.querySelectorAll('[role="toolbar"]');
    expect(toolbars).toHaveLength(1);
    const toolbar = toolbars[0] as HTMLElement;
    const keyboard = toolbar.querySelector<HTMLButtonElement>('button[role="switch"]');
    if (!keyboard) throw new Error("Keyboard switch was not folded into the toolbar");
    expect(keyboard.getAttribute("aria-label")).toBe("Show keyboard");
    expect(toolbar.querySelector('button[aria-label="Zoom"]')).not.toBeNull();
    expect(toolbar.querySelector('button[aria-label="Fit screen"]')).toBeNull();
    act(() => keyboard.click());
    expect(onToggle).toHaveBeenCalledTimes(1);
    // The same drawn visibility names the action that will happen next.
    await screen.mount({
      keyboard: { checked: true, disabled: false, onToggle },
      zoomSlot: <button aria-label="Zoom">Zoom</button>,
    });
    const hide = screen.toolbar().querySelector<HTMLButtonElement>('button[role="switch"]');
    expect(hide?.getAttribute("aria-label")).toBe("Hide keyboard");
  } finally {
    await screen.dispose();
  }
});

test("keeps the one Fit/Fill switch inside the same toolbar", async () => {
  const screen = setup("ios");
  const noop = () => {};
  try {
    await screen.mount({
      zoomSlot: (
        <MirrorZoomSwitch
          mode="fit"
          fitLabel="Fit screen"
          fitHint="Shows the whole picture"
          fillHint="Fills the view with the picture"
          disabled={false}
          fillDisabled={false}
          onSelect={noop}
        />
      ),
    });
    const toolbar = screen.toolbar();
    expect(toolbar.querySelector('button[aria-label="Fit screen"]')).not.toBeNull();
    expect(toolbar.querySelector('button[aria-label="Fill"]')).not.toBeNull();
  } finally {
    await screen.dispose();
  }
});

test("the input-mode switch paints the native mode and asks for the other one", async () => {
  const screen = setup("ios");
  const onSelect = vi.fn();
  try {
    await screen.mount({
      inputMode: { mode: "directTouch", pending: false, disabled: false, onSelect },
    });
    const chip = screen
      .toolbar()
      .querySelector<HTMLButtonElement>('button[role="switch"][aria-label="Input mode"]');
    if (!chip) throw new Error("Input-mode switch was not rendered");
    expect(chip.getAttribute("aria-checked")).toBe("false");
    expect(chip.getAttribute("aria-valuetext")).toBe("Direct Touch");
    expect(chip.getAttribute("data-hint")).toBe(
      "Off maps touches directly. On moves a pointer with finger travel.",
    );
    expect(chip.textContent).toContain("Direct Touch");
    act(() => chip.click());
    expect(onSelect).toHaveBeenCalledExactlyOnceWith("touchpad");
  } finally {
    await screen.dispose();
  }
});

test("a pending input-mode change is Touchpad-checked, busy and cannot be pressed again", async () => {
  const screen = setup("ios");
  const onSelect = vi.fn();
  try {
    await screen.mount({
      inputMode: { mode: "touchpad", pending: true, disabled: true, onSelect },
    });
    const chip = screen
      .toolbar()
      .querySelector<HTMLButtonElement>('button[role="switch"][aria-label="Input mode"]');
    if (!chip) throw new Error("Input-mode switch was not rendered");
    expect(chip.getAttribute("aria-checked")).toBe("true");
    expect(chip.getAttribute("aria-valuetext")).toBe("Switching input mode…");
    expect(chip.getAttribute("aria-busy")).toBe("true");
    expect(chip.disabled).toBe(true);
    expect(chip.textContent).toContain("Touchpad");
    act(() => chip.click());
    expect(onSelect).not.toHaveBeenCalled();
  } finally {
    await screen.dispose();
  }
});

test("a pending input-mode change still paints the native mode, never the ask", async () => {
  const screen = setup("ios");
  const onSelect = vi.fn();
  try {
    // The ask was Touchpad, but native still reports Direct Touch.
    await screen.mount({
      inputMode: { mode: "directTouch", pending: true, disabled: true, onSelect },
    });
    const chip = screen
      .toolbar()
      .querySelector<HTMLButtonElement>('button[role="switch"][aria-label="Input mode"]');
    if (!chip) throw new Error("Input-mode switch was not rendered");
    expect(chip.getAttribute("aria-checked")).toBe("false");
    expect(chip.getAttribute("aria-valuetext")).toBe("Switching input mode…");
    expect(chip.textContent).toContain("Direct Touch");
    expect(chip.textContent).not.toContain("Touchpad");
  } finally {
    await screen.dispose();
  }
});

test("no input-mode switch exists when the live grant does not offer it", async () => {
  const screen = setup("ios");
  try {
    await screen.mount();
    expect(screen.toolbar().querySelector('button[aria-label="Input mode"]')).toBeNull();
  } finally {
    await screen.dispose();
  }
});

// Expo folds Platform.OS in the react project. Unit still exercises both mutable mock values.
function compiledPlatform(projectName: string | undefined) {
  if (projectName !== "react") return null;
  return process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";
}

async function checkIOSBacking() {
  const ios = setup("ios");
  try {
    await ios.mount();
    expect(native.accessibility.isReduceTransparencyEnabled).toHaveBeenCalledTimes(1);
    expect(native.accessibility.isDarkerSystemColorsEnabled).toHaveBeenCalledTimes(1);
    const display = ios.toolbar().querySelector("button");
    expect(ios.toolbar().style.overflow).toBe("hidden");
    expect(ios.material()).toBe("glass");
    ios.emit("reduceTransparencyChanged", true);
    expect(ios.material()).toBe("opaque");
    expect(ios.toolbar().style.overflow).toBe("hidden");
    expect(ios.toolbar().firstElementChild).toHaveProperty(
      "style.backgroundColor",
      "rgb(244, 244, 245)",
    );
    expect(ios.toolbar().firstElementChild).toHaveProperty("style.borderColor", "rgb(39, 39, 42)");
    ios.emit("darkerSystemColorsChanged", true);
    ios.emit("reduceTransparencyChanged", false);
    expect(ios.material()).toBe("opaque");
    ios.emit("darkerSystemColorsChanged", false);
    expect(ios.material()).toBe("glass");
    expect(ios.toolbar().querySelector("button")).toBe(display);
    expect(native.accessibility.isHighTextContrastEnabled).not.toHaveBeenCalled();
  } finally {
    await ios.dispose();
  }

  const olderIOS = setup("ios", false);
  try {
    await olderIOS.mount();
    expect(olderIOS.material()).toBe("blur");
    olderIOS.emit("darkerSystemColorsChanged", true);
    expect(olderIOS.material()).toBe("opaque");
  } finally {
    await olderIOS.dispose();
  }
}

async function checkAndroidBacking() {
  const android = setup("android");
  try {
    await android.mount();
    expect(native.accessibility.isHighTextContrastEnabled).toHaveBeenCalledTimes(1);
    expect(android.material()).toBe("opaque");
    expect(android.toolbar().firstElementChild).toHaveProperty("style.borderColor", "");
    android.emit("highTextContrastChanged", true);
    expect(android.toolbar().firstElementChild).toHaveProperty(
      "style.borderColor",
      "rgb(39, 39, 42)",
    );
    expect(native.accessibility.isReduceTransparencyEnabled).not.toHaveBeenCalled();
    expect(native.accessibility.isDarkerSystemColorsEnabled).not.toHaveBeenCalled();
  } finally {
    await android.dispose();
  }
}

test("switches the backing in place for platform preferences", async ({ task }) => {
  const platform = compiledPlatform(task.file.projectName);
  if (platform !== "android") await checkIOSBacking();
  if (platform !== "ios") await checkAndroidBacking();
});

async function checkPendingAndroidContrast() {
  const android = setup("android");
  const contrast = Promise.withResolvers<boolean>();
  native.accessibility.isHighTextContrastEnabled.mockReturnValue(contrast.promise);
  try {
    await android.mount();
    const backing = () => android.toolbar().firstElementChild;
    expect(backing()).toHaveProperty("style.borderColor", "rgb(39, 39, 42)");
    android.emit("highTextContrastChanged", false);
    expect(backing()).toHaveProperty("style.borderColor", "");
    await act(async () => contrast.resolve(true));
    expect(backing()).toHaveProperty("style.borderColor", "");
  } finally {
    await android.dispose();
  }
  expect(native.remove.mock.calls).toEqual([["highTextContrastChanged"]]);
  expect(native.listeners.size).toBe(0);
}

test("keeps unknown preferences opaque, ignores stale reads, and removes listeners", async ({
  task,
}) => {
  if (compiledPlatform(task.file.projectName) === "android") return checkPendingAndroidContrast();

  const ios = setup("ios");
  const transparency = Promise.withResolvers<boolean>();
  native.accessibility.isReduceTransparencyEnabled.mockReturnValue(transparency.promise);
  native.accessibility.isDarkerSystemColorsEnabled.mockRejectedValue(new Error("unavailable"));
  try {
    await ios.mount();
    expect(ios.material()).toBe("opaque");
    ios.emit("reduceTransparencyChanged", false);
    expect(ios.material()).toBe("opaque");
    ios.emit("reduceTransparencyChanged", true);
    await act(async () => transparency.resolve(false));
    expect(ios.material()).toBe("opaque");
    ios.emit("darkerSystemColorsChanged", false);
    expect(ios.material()).toBe("opaque");
    ios.emit("reduceTransparencyChanged", false);
    expect(ios.material()).toBe("glass");
  } finally {
    await ios.dispose();
  }
  expect(native.remove.mock.calls).toEqual([
    ["reduceTransparencyChanged"],
    ["darkerSystemColorsChanged"],
  ]);
  expect(native.listeners.size).toBe(0);
});

test("at the largest font scale the rail capsule drops the name but keeps every state word", async () => {
  const screen = setup("ios");
  const keyboard = { checked: true, disabled: false, onToggle: () => {} };
  try {
    // 560 is the capsule's widest pane: here the name is drawn at normal type.
    await screen.mount({ maxWidth: 560, column: true, fontScale: 1, keyboard });
    expect(screen.container.textContent).toContain("Display 1");
    expect(screen.container.textContent).toContain("Hide keyboard");
    expect(screen.container.textContent).toContain("Disconnect");

    await screen.mount({ maxWidth: 560, column: true, fontScale: 2, keyboard });
    const toolbar = screen.toolbar();
    // AX type drops the drawn name, never the control's accessible name.
    expect(screen.container.textContent).not.toContain("Display 1");
    expect(
      toolbar.querySelector<HTMLButtonElement>('button[aria-label="Display 1. Open options"]'),
    ).not.toBeNull();
    // The state words are still drawn, and the switch still reads checked.
    expect(screen.container.textContent).toContain("Hide keyboard");
    expect(screen.container.textContent).toContain("Disconnect");
    const keyboardChip = toolbar.querySelector<HTMLButtonElement>(
      'button[aria-label="Hide keyboard"]',
    );
    expect(keyboardChip?.getAttribute("aria-checked")).toBe("true");
    // The column is a floor, not a fixed height: chips stack and grow.
    expect(toolbar.getAttribute("data-class")).toContain("flex-col");
    expect(toolbar.style.minHeight).toBe("56px");
    expect(toolbar.style.height).toBe("");
  } finally {
    await screen.dispose();
  }
});
