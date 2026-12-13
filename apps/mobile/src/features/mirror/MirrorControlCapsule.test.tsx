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
    accessibilityRole,
    accessibilityLabel,
  }: ComponentProps<typeof import("react-native").View>) => {
    const colors = Object.assign({}, ...[style].flat()) as import("react-native").ViewStyle;
    return (
      <div
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        style={{
          backgroundColor:
            typeof colors.backgroundColor === "string" ? colors.backgroundColor : undefined,
          borderColor: typeof colors.borderColor === "string" ? colors.borderColor : undefined,
          overflow: colors.overflow,
        }}
      >
        {children}
      </div>
    );
  },
  Pressable: ({
    accessibilityLabel,
    accessibilityRole,
    children,
    onPress,
  }: {
    accessibilityLabel?: string;
    accessibilityRole?: string;
    children?: ReactNode;
    onPress?: () => void;
  }) => (
    <button role={accessibilityRole} aria-label={accessibilityLabel} onClick={onPress}>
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
import { ZoomControls } from "./ZoomControls";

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
            fitAvailable
            fitLabel="Fit screen"
            fitHint="Shows the whole picture"
            fontScale={1}
            maxWidth={328}
            acting={false}
            disconnecting={false}
            captureToken={() => {
              throw new Error("unexpected ownership capture");
            }}
            onOpenDisplay={noop}
            onFit={noop}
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
    expect(keyboard.getAttribute("aria-label")).toBe("Keyboard");
    expect(toolbar.querySelector('button[aria-label="Zoom"]')).not.toBeNull();
    expect(toolbar.querySelector('button[aria-label="Fit screen"]')).toBeNull();
    act(() => keyboard.click());
    expect(onToggle).toHaveBeenCalledTimes(1);
  } finally {
    await screen.dispose();
  }
});

test("keeps the open zoom options inside the same toolbar", async () => {
  const screen = setup("ios");
  const noop = () => {};
  try {
    await screen.mount({
      zoomSlot: (
        <ZoomControls
          open
          embedded
          maxWidth={328}
          percent="100%"
          canZoomIn
          canZoomOut
          fitAvailable
          fitLabel="Fit screen"
          fitHint="Shows the whole picture"
          fillAvailable
          disabled={false}
          onToggle={noop}
          onZoomIn={noop}
          onZoomOut={noop}
          onFit={noop}
          onFill={noop}
        />
      ),
    });
    const toolbar = screen.toolbar();
    for (const label of ["Zoom out", "Zoom in", "Fit screen", "Fill"]) {
      expect(toolbar.querySelector(`button[aria-label="${label}"]`)).not.toBeNull();
    }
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
