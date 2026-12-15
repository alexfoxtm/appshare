/**
 * Screen-level regression pin for the Add Mac (pairing) sheet.
 *
 * The sheet keeps one stable frame in every state:
 *
 * 1. Title and primary rows — the native sheet is titled "Add Mac", and when
 *    Wi-Fi pairing is available the three Find/Compare/Done step headers draw
 *    in that order as headers with their exact spoken labels.
 * 2. One primary action per state — an available Wi-Fi route offers exactly
 *    one primary ("Find nearby Macs"); a build with no pairing route offers
 *    none. A second primary, or a state with none where one is required,
 *    fails the pin.
 * 3. Disabled, never removed — while a pairing attempt runs, Find, Scan (iOS)
 *    and the exit stay drawn, disabled, and refuse presses; they enable again
 *    when it settles.
 * 4. A11y roles and labels of the key controls — the Find press is a button
 *    named by its text with a disabled state, and the step rows are headers.
 * 5. No centered-modal trap — every state keeps exactly one exit, and the
 *    native presentation is dismissible whenever no attempt owns it (it is
 *    held only while busy, with the exit still drawn).
 *
 * Already pinned elsewhere, so not repeated here (skipped):
 * - No text ingress, the unavailable copy, and the Android Close flow
 *   (`PairEnvironmentSheet.test.tsx`).
 * - Scan hidden until the anchor reports an exact int32 tag, and the anchored
 *   request shape (`PairEnvironmentSheet.test.tsx`).
 * - Step label text and state changes, the one local button, error copy and
 *   stale-completion ownership (`PairEnvironmentSheet.test.tsx`).
 * - The Duo sheet's Close rail (`components/ui/Sheet.test.tsx`).
 */

import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";

const harness = vi.hoisted(() => ({
  platform: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as
    | "android"
    | "ios",
  available: false,
  local: false,
  access: "unknown" as "granted" | "denied" | "unknown",
  present: vi.fn(),
  cancel: vi.fn(),
  cancelNetwork: vi.fn(),
  discovery: {
    listeners: [] as Array<(event: Record<string, unknown>) => void>,
    token: "",
    starts: 0,
    stop: vi.fn(),
  },
  anchorTag: null as unknown,
  pending: undefined as Promise<unknown> | undefined,
  sheetDismissDisabled: [] as Array<boolean | undefined>,
  headerTitles: [] as Array<string | undefined>,
}));

vi.hoisted(() => {
  // PairingAnchor looks up the Android view while its module is imported.
  vi.stubGlobal("expo", {
    getViewConfig: (moduleName: string, viewName?: string) =>
      moduleName === (harness.platform === "android" ? "AppShareHome" : "AppShareNetwork") &&
      viewName === "PairingAnchor"
        ? {}
        : null,
  });
});

afterEach(() => {
  harness.available = false;
  harness.local = false;
  harness.present.mockReset();
  harness.cancel.mockReset();
  harness.cancelNetwork.mockReset();
  harness.discovery.listeners.length = 0;
  harness.discovery.token = "";
  harness.discovery.starts = 0;
  harness.discovery.stop.mockReset();
  harness.anchorTag = null;
  harness.pending = undefined;
  harness.sheetDismissDisabled.length = 0;
  harness.headerTitles.length = 0;
});

vi.mock("expo", async () => {
  const React = await import("react");
  return {
    requireOptionalNativeModule: () => ({
      isHomePairingAvailable: () => harness.local,
      localNetworkAccess: () => harness.access,
      presentHomePairing: harness.present,
      cancelHomePairing: harness.cancel,
      listHomeMacs: vi.fn(),
      forgetHomeMac: vi.fn(),
      addListener: (_name: string, listener: (event: Record<string, unknown>) => void) => {
        harness.discovery.listeners.push(listener);
        return {
          remove: () => {
            const index = harness.discovery.listeners.indexOf(listener);
            if (index >= 0) harness.discovery.listeners.splice(index, 1);
          },
        };
      },
      startHomeDiscovery: () => {
        harness.discovery.starts += 1;
        harness.discovery.token = `discovery-${harness.discovery.starts}`;
        return harness.discovery.token;
      },
      stopHomeDiscovery: harness.discovery.stop,
    }),
    requireNativeView: () =>
      React.forwardRef(function FakeAnchor(
        props: { readonly onLayout?: () => void; readonly testID?: string },
        ref: unknown,
      ) {
        React.useImperativeHandle(ref as never, () => ({ fakeAnchor: true }), []);
        React.useEffect(() => {
          props.onLayout?.();
        }, [props.onLayout, props.testID]);
        return null;
      }),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = { isFocused: () => true, addListener: () => () => {} };
  return { useNavigation: () => navigation };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: harness.platform, Version: 34 },
    useWindowDimensions: () => ({ width: 390, height: 844, fontScale: 1 }),
    AppState: {
      currentState: "active",
      isAvailable: true,
      addEventListener: () => ({ remove: () => {} }),
    },
    AccessibilityInfo: {
      announceForAccessibility: () => {},
      setAccessibilityFocus: () => {},
      addEventListener: () => ({ remove: () => {} }),
      isScreenReaderEnabled: async () => false,
    },
    Linking: { openSettings: async () => {} },
    Pressable: ({
      onPress,
      disabled,
      accessibilityRole,
      accessibilityLabel,
      accessibilityState,
      children,
    }: {
      onPress: () => void;
      disabled?: boolean;
      accessibilityRole?: string;
      accessibilityLabel?: string;
      accessibilityState?: { disabled?: boolean };
      children: ReactNode;
    }) => (
      <button
        role={accessibilityRole}
        aria-label={accessibilityLabel}
        aria-disabled={accessibilityState?.disabled ?? disabled}
        disabled={disabled}
        onClick={disabled ? undefined : onPress}
      >
        {children}
      </button>
    ),
    View: (props: {
      readonly children?: ReactNode;
      readonly accessibilityRole?: string;
      readonly accessibilityLabel?: string;
    }) =>
      React.createElement(
        "div",
        { role: props.accessibilityRole, "aria-label": props.accessibilityLabel },
        props.children,
      ),
    findNodeHandle: () => harness.anchorTag,
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: {
      readonly children?: ReactNode;
      readonly accessibilityRole?: string;
      readonly accessibilityLiveRegion?: string;
    }) =>
      React.createElement(
        "span",
        {
          role: props.accessibilityRole,
          "aria-live": props.accessibilityLiveRegion,
        },
        props.children,
      ),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: {
      readonly label: string;
      readonly disabled?: boolean;
      readonly onPress: () => void;
    }) =>
      React.createElement(
        "button",
        { "aria-label": props.label, disabled: props.disabled, onClick: props.onPress },
        props.label,
      ),
  };
});

vi.mock("./ConnectionScrollView", () => ({
  ConnectionScrollView: ({ children }: { readonly children: ReactNode }) => <div>{children}</div>,
}));

vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("react-native-safe-area-context", () => ({
  SafeAreaProvider: "div",
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
  SafeAreaView: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
// Not a Duo: the sheet keeps Close in its header (Sheet.test covers the Duo rail).
vi.mock("../../native/native-layout-metrics", () => ({ useNativeLayoutMetrics: () => null }));
vi.mock("../../components/ui/GlassSurface", () => ({ GlassSurface: () => null }));
vi.mock("../../native/ThemedScreenStack", () => ({
  NativeScreen: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  NativeHeader: (props: {
    title?: string;
    headerRightBarButtonItems?: ReadonlyArray<{
      accessibilityLabel?: string;
      disabled?: boolean;
      onPress?: () => void;
    }>;
  }) => {
    harness.headerTitles.push(props.title);
    return (
      <div data-native-header data-title={props.title}>
        {(props.headerRightBarButtonItems ?? []).map((item) => (
          <button
            key={item.accessibilityLabel}
            aria-label={item.accessibilityLabel}
            disabled={item.disabled}
            onClick={item.onPress}
          >
            {item.accessibilityLabel}
          </button>
        ))}
      </div>
    );
  },
}));

vi.mock("react-native-screens", () => ({
  FormSheet: (props: { children: ReactNode; isOpen: boolean; preventNativeDismiss?: boolean }) => {
    harness.sheetDismissDisabled.push(props.preventNativeDismiss);
    return <div data-open={props.isOpen}>{props.children}</div>;
  },
  ScreenStack: ({ children }: { children: ReactNode }) => <div data-stack>{children}</div>,
}));

vi.mock("../../connection/pairing-command", () => ({
  scanPairing: { kind: "scan-pairing" },
  isAppSharePairingAvailable: () => harness.available,
  cancelNetworkPairing: harness.cancelNetwork,
}));

vi.mock("./PairingScanCard", async () => {
  const React = await import("react");
  return {
    PairingScanCard: (props: { readonly disabled: boolean; readonly onScanPress: () => void }) =>
      React.createElement(
        "button",
        {
          "aria-label": "Scan AppShare Network QR",
          "aria-disabled": props.disabled,
          disabled: props.disabled,
          onClick: props.disabled ? undefined : props.onScanPress,
        },
        "Tap to scan",
      ),
  };
});

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand: () => async () => harness.pending,
}));

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<PairEnvironmentSheet onClose={() => {}} onSaved={() => {}} />));
  const exit = () =>
    [...container.querySelectorAll("button")].filter(
      (candidate) =>
        candidate.getAttribute("aria-label") === "Close" ||
        candidate.getAttribute("aria-label") === "Close Add Mac",
    );
  const primary = () =>
    [...container.querySelectorAll("button")].filter(
      (candidate) => candidate.textContent === "Find nearby Macs",
    );
  const scan = () =>
    [...container.querySelectorAll("button")].filter(
      (candidate) => candidate.getAttribute("aria-label") === "Scan AppShare Network QR",
    );
  const stepHeaders = () =>
    [...container.querySelectorAll('[role="header"][aria-label^="Step "]')].map((header) =>
      header.getAttribute("aria-label"),
    );
  return {
    container,
    exit,
    primary,
    scan,
    stepHeaders,
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

it("keeps the Add Mac title, one exit and exactly the state's primary action", () => {
  harness.available = false;
  harness.local = false;
  const bare = setup();
  // No pairing route: no primary action, but the exit stays.
  expect(bare.primary()).toHaveLength(0);
  expect(bare.scan()).toHaveLength(0);
  expect(bare.exit()).toHaveLength(1);
  expect(bare.text()).toContain("Add Mac");
  if (harness.platform === "ios") {
    expect(harness.headerTitles).toContain("Add Mac");
  }
  bare[Symbol.dispose]();

  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  const local = setup();
  // An available Wi-Fi route: exactly one primary, still one exit.
  expect(local.primary()).toHaveLength(1);
  expect(local.exit()).toHaveLength(1);
  // The rows are Find, Compare, Done, each a header with its spoken label.
  expect(local.stepHeaders()).toEqual([
    "Step 1 of 3: Find. Now.",
    "Step 2 of 3: Compare. Next.",
    "Step 3 of 3: Done. Next.",
  ]);
  // The primary is a real button, enabled while idle.
  const find = local.primary()[0]!;
  expect(find.getAttribute("role")).toBe("button");
  expect(find.disabled).toBe(false);
  // iOS adds the scan route beside it; Android has no scan card.
  expect(local.scan()).toHaveLength(harness.platform === "ios" ? 1 : 0);
  local[Symbol.dispose]();
});

it("keeps Find, Scan and the exit drawn but disabled while pairing runs", async () => {
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  let settle!: (value: unknown) => void;
  harness.present.mockReturnValueOnce(
    new Promise((resolve) => {
      settle = resolve;
    }),
  );
  using sheet = setup();
  await act(async () => {
    sheet.primary()[0]!.click();
  });
  // The attempt owns the sheet: every control is still drawn, disabled.
  expect(sheet.primary()).toHaveLength(1);
  expect(sheet.primary()[0]!.disabled).toBe(true);
  expect(sheet.primary()[0]!.getAttribute("aria-disabled")).toBe("true");
  expect(sheet.exit()).toHaveLength(1);
  expect(sheet.exit()[0]!.disabled).toBe(true);
  expect(sheet.scan()).toHaveLength(harness.platform === "ios" ? 1 : 0);
  for (const scan of sheet.scan()) expect(scan.disabled).toBe(true);
  // The native presentation is held only while busy, never undismissable
  // without an exit drawn.
  expect(harness.sheetDismissDisabled.at(-1)).toBe(true);

  await act(async () => settle({ status: "cancelled" }));
  expect(sheet.primary()[0]!.disabled).toBe(false);
  expect(harness.sheetDismissDisabled.at(-1)).toBe(false);
});
