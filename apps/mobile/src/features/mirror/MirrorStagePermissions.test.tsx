/**
 * The inactive panel's recovery actions: this phone's permission offers Open
 * Settings (which opens the system Settings), a Mac permission names the Mac
 * place without a phone button that cannot fix it, and retry and display
 * diagnoses keep exactly their old buttons.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import { InactiveMirrorPanel } from "./MirrorStage";
import type { MirrorProblem } from "./mirrorDiagnosis";

const openSettings = vi.hoisted(() => vi.fn<() => Promise<void>>());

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
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({
    appearance: { baseFontSize: 16 },
    mirrorFrameRate: "auto" as const,
    setMirrorFrameRate: () => {},
  }),
}));
vi.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: async () => undefined,
  deactivateKeepAwake: async () => undefined,
}));
vi.mock("expo-clipboard", () => ({ getStringAsync: async () => "" }));
vi.mock("expo", () => ({
  Platform: { OS: "ios" },
  requireNativeView: () => () => null,
  requireOptionalNativeModule: () => null,
}));

vi.mock("react-native", () => {
  const View = ({ children, testID }: { children?: ReactNode; testID?: string }) => (
    <div data-testid={testID}>{children}</div>
  );
  const ScrollView = ({
    children,
    contentContainerStyle,
  }: {
    children?: ReactNode;
    contentContainerStyle?: Record<string, unknown>;
  }) => (
    <div data-scroll="true" data-content-style={JSON.stringify(contentContainerStyle)}>
      {children}
    </div>
  );
  return {
    View,
    ScrollView,
    ActivityIndicator: () => null,
    Platform: { OS: "ios" },
    findNodeHandle: () => 42,
    AccessibilityInfo: {
      isScreenReaderEnabled: async () => false,
      isReduceMotionEnabled: async () => false,
      addEventListener: () => ({ remove() {} }),
      setAccessibilityFocus: () => {},
      announceForAccessibility: () => {},
    },
    AppState: { addEventListener: () => ({ remove() {} }) },
    BackHandler: { addEventListener: () => ({ remove: () => {} }) },
    Linking: { openSettings },
    useWindowDimensions: () => ({ width: 390, height: 844, fontScale: 1 }),
    Animated: { createAnimatedComponent: <T,>(component: T) => component },
    Pressable: ({
      children,
      onPress,
    }: {
      children?: ReactNode | (() => ReactNode);
      onPress?: () => void;
    }) => (
      <button onClick={onPress}>{typeof children === "function" ? children() : children}</button>
    ),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = { addListener: () => () => {} };
  return { useNavigation: () => navigation };
});
vi.mock("expo-image", () => ({ Image: () => null }));
vi.mock("expo-constants", () => ({ default: { expoConfig: { version: "0.7.0" } } }));
vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));
vi.mock("react-native-keyboard-controller", () => ({
  useKeyboardState: (select: (state: { isVisible: boolean; height: number }) => unknown) =>
    select({ isVisible: false, height: 0 }),
}));
vi.mock("react-native-gesture-handler", () => ({
  GestureDetector: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../lib/useHoverGesture", () => ({
  useHoverGesture: () => ({ hovered: false, hoverGesture: {} }),
}));
vi.mock("../../native/AndroidHingeObserver", () => ({ AndroidHingeObserver: () => null }));
vi.mock("../../native/NativeLayoutObserver", () => ({ NativeLayoutObserver: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: () => null,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children, className }: { children: ReactNode; className?: string }) => (
    <span data-class={className}>{children}</span>
  ),
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button aria-label={label} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/GlassSurface", () => ({
  GlassSurface: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/ListToggleRow", () => ({ ListToggleRow: () => null }));
vi.mock("../../components/ui/OverlayPortal", () => ({
  OverlayPortal: ({ children }: { children: ReactNode }) => children,
}));
vi.mock("../../components/ui/Sheet", () => ({
  Sheet: ({ children }: { children: ReactNode }) => <section>{children}</section>,
}));
vi.mock("./useMirrorKeyboard", () => ({
  useMirrorKeyboard: () => ({ height: 0, lift: 0, reservedHeight: 0 }),
}));
vi.mock("./MirrorSpacesRow", () => ({ MirrorSpacesRow: () => null }));
vi.mock("./useMirrorPosture", () => ({ useMirrorPosture: () => null }));

const permissionProblem: MirrorProblem = {
  kind: "permissionDenied",
  title: "Allow access to continue",
  detail: "Turn on the missing permission for AppShare, then try again.",
  steps: [{ label: "Allow Local Network", state: "blocked" }],
  action: "openPermissions",
};

const macPermissionProblem: MirrorProblem = {
  kind: "permissionDenied",
  title: "Allow access to continue",
  detail: "Turn on the missing permission for AppShare, then try again.",
  steps: [
    {
      label: "Allow Screen Recording on your Mac in System Settings › Privacy & Security",
      state: "blocked",
    },
  ],
};

const retryProblem: MirrorProblem = {
  kind: "macUnreachable",
  title: "Can’t reach this Mac",
  detail: "Check that both devices are on the same network.",
  steps: [{ label: "The Mac is awake and unlocked", state: "blocked" }],
  action: "retry",
};

const displayProblem: MirrorProblem = {
  kind: "windowNotOffered",
  title: "No window to share",
  detail: "The Mac isn’t offering a window right now.",
  steps: [{ label: "The Mac offers a window", state: "blocked" }],
  action: "openDisplay",
};

async function renderPanel(
  problem: MirrorProblem | null,
  options: {
    canRetry?: boolean;
    onOpenDisplay?: () => void;
    guidance?: string | null;
    padding?: { top: number; right: number; bottom: number; left: number };
    opening?: string | null;
    recovery?: "macLocked" | "macSessionUnavailable" | null;
    retrying?: boolean;
    title?: string;
  } = {},
) {
  const container = document.createElement("div");
  const root = createRoot(container);
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  await act(async () =>
    root.render(
      <InactiveMirrorPanel
        title={options.title ?? "Mirror"}
        guidance={options.guidance ?? null}
        loading={false}
        error={null}
        foreignMac={false}
        closedReason={null}
        recovery={options.recovery ?? null}
        padding={options.padding ?? { top: 0, right: 0, bottom: 0, left: 0 }}
        problem={problem}
        retrying={options.retrying ?? false}
        actionable={true}
        canRetry={options.canRetry ?? true}
        opening={options.opening ?? null}
        onOpenDisplay={options.onOpenDisplay}
        onRetry={() => {}}
        onExit={() => {}}
      />,
    ),
  );
  const button = (label: string) =>
    container.querySelector<HTMLButtonElement>(`[aria-label="${label}"]`);
  const contentStyle = () => {
    const scroll = container.querySelector<HTMLElement>('[data-scroll="true"]');
    return JSON.parse(scroll?.dataset.contentStyle ?? "{}") as Record<string, unknown>;
  };
  return {
    button,
    container,
    contentStyle,
    async press(label: string) {
      await act(async () => button(label)!.click());
    },
    unmount() {
      root.unmount();
    },
  };
}

beforeEach(() => {
  openSettings.mockClear();
  openSettings.mockResolvedValue(undefined);
});

it("a permission diagnosis offers Open Settings, which opens Settings", async () => {
  const panel = await renderPanel(permissionProblem);
  expect(panel.button("Open Settings")).not.toBeNull();
  expect(panel.button("Back")).not.toBeNull();
  await panel.press("Open Settings");
  expect(openSettings).toHaveBeenCalledTimes(1);
  panel.unmount();
});

it("a permission diagnosis offers neither Retry nor Display", async () => {
  const panel = await renderPanel(permissionProblem, { onOpenDisplay: () => {} });
  expect(panel.button("Retry")).toBeNull();
  expect(panel.button("Display")).toBeNull();
  panel.unmount();
});

it("a Mac permission names the Mac place and draws no phone Settings button", async () => {
  const panel = await renderPanel(macPermissionProblem);
  expect(panel.button("Open Settings")).toBeNull();
  expect(panel.button("Back")).not.toBeNull();
  expect(panel.container.textContent).toContain(
    "Allow Screen Recording on your Mac in System Settings › Privacy & Security",
  );
  panel.unmount();
});

it("a retry diagnosis still offers Retry and no Open Settings", async () => {
  const panel = await renderPanel(retryProblem);
  expect(panel.button("Retry")).not.toBeNull();
  expect(panel.button("Open Settings")).toBeNull();
  panel.unmount();
});

it("a display diagnosis still offers Display and no Open Settings", async () => {
  const panel = await renderPanel(displayProblem, { onOpenDisplay: () => {} });
  expect(panel.button("Display")).not.toBeNull();
  expect(panel.button("Open Settings")).toBeNull();
  panel.unmount();
});

it("a display diagnosis without a card draws no Display button", async () => {
  const panel = await renderPanel(displayProblem);
  expect(panel.button("Display")).toBeNull();
  expect(panel.button("Open Settings")).toBeNull();
  panel.unmount();
});

it("keeps the inactive guidance readable on the black stage in either appearance", async () => {
  const guidance = "Waiting for the Mac to share its screen.";
  const panel = await renderPanel(null, { guidance });
  const line = [...panel.container.querySelectorAll("span[data-class]")].find(
    (span) => span.textContent === guidance,
  );
  // The stage is fixed black in both appearances: the body pair, never the
  // light theme's muted role (4.23:1 there).
  expect(line?.getAttribute("data-class")).toContain("text-[#BFC1C7]");
  expect(line?.getAttribute("data-class")).not.toContain("text-foreground-muted");
  panel.unmount();
});

it("centres inside the slot and keeps the padding of every edge", async () => {
  const panel = await renderPanel(permissionProblem, {
    padding: { top: 8, right: 10, bottom: 60, left: 12 },
  });
  const style = panel.contentStyle();
  // flexGrow + center is the "center when it fits, scroll when it overflows"
  // contract of a ScrollView's content container.
  expect(style.flexGrow).toBe(1);
  expect(style.justifyContent).toBe("center");
  expect(style.paddingTop).toBe(8);
  expect(style.paddingBottom).toBe(60);
  expect(style.paddingLeft).toBe(12 + 32);
  expect(style.paddingRight).toBe(10 + 32);
  panel.unmount();
});

it("names the display being opened in place of the generic start line", async () => {
  const panel = await renderPanel(null, { title: "Starting the share…", opening: "Desk" });
  expect(panel.container.textContent).toContain("Opening Desk");
  expect(panel.container.textContent).not.toContain("Starting the share…");
  // The opening is a wait: it keeps its exit while it runs.
  expect(panel.button("Back")).not.toBeNull();
  panel.unmount();
});

it("lets a diagnosis outrank an opening name", async () => {
  const panel = await renderPanel(permissionProblem, { opening: "Desk" });
  expect(panel.container.textContent).toContain("Allow access to continue");
  expect(panel.container.textContent).not.toContain("Opening Desk");
  panel.unmount();
});

it("keeps the Mac-side instruction under a native retry, with an exit and no Retry", async () => {
  const panel = await renderPanel(null, {
    title: "Reconnecting…",
    retrying: true,
    recovery: "macLocked",
  });
  expect(panel.container.textContent).toContain(
    "After unlocking on the Mac, try connecting again.",
  );
  expect(panel.button("Retry")).toBeNull();
  expect(panel.button("Cancel")).not.toBeNull();
  panel.unmount();
});

it("offers a way out of a native retry that has no diagnosis", async () => {
  const panel = await renderPanel(null, { title: "Reconnecting…", retrying: true });
  expect(panel.button("Back")).not.toBeNull();
  panel.unmount();
});
