import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterAll, afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";
import { appSharePairingErrorText } from "./pairing";
import { takeSavedMacIntent } from "./savedMacs";
import { home, type Copy, type Row } from "../../connection/homePairing";

const harness = vi.hoisted(() => ({
  platform: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  hinge: false,
  available: false,
  local: false,
  access: "unknown" as "granted" | "denied" | "unknown",
  openSettings: vi.fn(),
  announce: vi.fn(),
  focus: vi.fn(),
  appState: {
    current: "active",
    listeners: [] as Array<(state: string) => void>,
  },
  present: vi.fn(),
  cancel: vi.fn(),
  cancelNetwork: vi.fn(),
  savedRows: [] as Array<{
    macId: string;
    name: string;
    source: "wifi" | "network" | "legacy";
    state: "saved" | "re-pair-required";
    revision: string;
  }>,
  forget: vi.fn(),
  discovery: {
    listeners: [] as Array<(event: Record<string, unknown>) => void>,
    token: "",
    starts: 0,
    stop: vi.fn(),
  },
  anchorTag: null as unknown,
  anchorTestIDs: [] as Array<string | undefined>,
  scanCalls: [] as Array<{
    anchorTag: number;
    mountToken: string;
    requestId: string;
    copy?: Record<string, string>;
  }>,
  result: undefined as unknown,
  pending: undefined as Promise<unknown> | undefined,
  respond: undefined as ((input: unknown) => Promise<unknown>) | undefined,
  sheetDismissDisabled: [] as Array<boolean | undefined>,
  // Every isOpen prop the native presentation received, in order. A `true`
  // after a native dismissal is a re-presented (ghost) sheet.
  formSheetOpen: [] as boolean[],
  right: 0,
  formSheet: null as null | { onDismiss?: () => void; onNativeDismiss?: () => void },
  focused: true,
  blurListeners: [] as Array<() => void>,
  pageModal: false,
  pageEscape: null as null | (() => void),
  window: { width: 390, height: 844 },
  regions: [] as Array<{
    kind: "division" | "occlusion";
    x: number;
    y: number;
    width: number;
    height: number;
  }>,
}));

const dialog = vi.hoisted(() => ({ confirm: vi.fn(), alert: vi.fn() }));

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

afterAll(() => {
  vi.unstubAllGlobals();
});

vi.mock("expo", async () => {
  const React = await import("react");
  return {
    requireOptionalNativeModule: () => ({
      isHomePairingAvailable: () => harness.local,
      localNetworkAccess: () => harness.access,
      presentHomePairing: harness.present,
      cancelHomePairing: harness.cancel,
      listHomeMacs: async () => ({ status: "ready", rows: harness.savedRows }),
      forgetHomeMac: harness.forget,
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
          harness.anchorTestIDs.push(props.testID);
          props.onLayout?.();
        }, [props.onLayout, props.testID]);
        return null;
      }),
  };
});

vi.mock("@react-navigation/native", () => {
  const navigation = {
    isFocused: () => harness.focused,
    addListener: (event: string, listener: () => void) => {
      if (event === "blur") harness.blurListeners.push(listener);
      return () => {
        const index = harness.blurListeners.indexOf(listener);
        if (index >= 0) harness.blurListeners.splice(index, 1);
      };
    },
  };
  return { useNavigation: () => navigation };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: harness.platform, Version: 34 },
    useWindowDimensions: () => ({ ...harness.window, fontScale: 1 }),
    AppState: {
      get currentState() {
        return harness.appState.current;
      },
      isAvailable: true,
      addEventListener: (_event: string, listener: (state: string) => void) => {
        harness.appState.listeners.push(listener);
        return {
          remove: () => {
            const index = harness.appState.listeners.indexOf(listener);
            if (index >= 0) harness.appState.listeners.splice(index, 1);
          },
        };
      },
    },
    AccessibilityInfo: {
      announceForAccessibility: harness.announce,
      setAccessibilityFocus: harness.focus,
      addEventListener: () => ({ remove: () => {} }),
      isScreenReaderEnabled: async () => false,
    },
    Linking: { openSettings: harness.openSettings },
    Pressable: ({
      onPress,
      disabled,
      children,
      accessibilityLabel,
    }: {
      onPress: () => void;
      disabled?: boolean;
      children: ReactNode;
      accessibilityLabel?: string;
    }) => (
      <button aria-label={accessibilityLabel} disabled={disabled} onClick={onPress}>
        {children}
      </button>
    ),
    View: (props: {
      readonly children?: ReactNode;
      readonly accessibilityLabel?: string;
      readonly accessibilityViewIsModal?: boolean;
      readonly onAccessibilityEscape?: () => void;
      readonly style?: object;
      readonly testID?: string;
    }) => {
      if (props.testID === "pair-environment-page") {
        harness.pageModal = props.accessibilityViewIsModal === true;
        harness.pageEscape = props.onAccessibilityEscape ?? null;
      }
      return React.createElement(
        "div",
        {
          "aria-label": props.accessibilityLabel,
          "data-testid": props.testID,
          style: props.style,
        },
        props.children,
      );
    },
    ScrollView: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
    findNodeHandle: () => harness.anchorTag,
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("../../components/ui/Dialog", () => dialog);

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
        { disabled: props.disabled, onClick: props.onPress },
        props.label,
      ),
  };
});

vi.mock("./ConnectionScrollView", () => ({
  ConnectionScrollView: ({
    children,
    duoRailReserved,
  }: {
    readonly children: ReactNode;
    readonly duoRailReserved?: boolean;
  }) => (
    <div data-scroll data-duo-rail-reserved={duoRailReserved ? "true" : undefined}>
      {children}
    </div>
  ),
}));

vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("react-native-safe-area-context", () => ({
  SafeAreaProvider: "div",
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: harness.right }),
  SafeAreaView: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
// Not a Duo by default: the sheet keeps Close in its header (Sheet.test covers the Duo rail).
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () =>
    harness.hinge
      ? {
          hasHinge: true,
          width: harness.window.width,
          height: harness.window.height,
          reservedRegions: harness.regions,
        }
      : null,
}));
vi.mock("../../components/ui/GlassSurface", async () => {
  const React = await import("react");
  return {
    GlassSurface: (props: {
      readonly children?: ReactNode;
      readonly testID?: string;
      readonly style?: object;
    }) =>
      React.createElement(
        "div",
        { "data-testid": props.testID, style: props.style },
        props.children,
      ),
  };
});
vi.mock("../../native/ThemedScreenStack", () => ({
  NativeScreen: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  NativeHeader: (props: {
    title?: string;
    headerRightBarButtonItems?: ReadonlyArray<{
      accessibilityLabel?: string;
      identifier?: string;
      disabled?: boolean;
      onPress?: () => void;
    }>;
  }) => (
    <div data-native-header data-title={props.title}>
      {(props.headerRightBarButtonItems ?? []).map((item) => (
        <button
          key={item.identifier ?? item.accessibilityLabel}
          aria-label={item.accessibilityLabel}
          data-identifier={item.identifier}
          disabled={item.disabled}
          onClick={item.onPress}
        >
          {item.accessibilityLabel}
        </button>
      ))}
    </div>
  ),
}));

vi.mock("react-native-screens", () => ({
  FormSheet: (props: {
    children: ReactNode;
    isOpen: boolean;
    preventNativeDismiss?: boolean;
    onDismiss?: () => void;
    onNativeDismiss?: () => void;
  }) => {
    harness.sheetDismissDisabled.push(props.preventNativeDismiss);
    harness.formSheetOpen.push(props.isOpen);
    harness.formSheet = { onDismiss: props.onDismiss, onNativeDismiss: props.onNativeDismiss };
    return <div data-open={props.isOpen}>{props.children}</div>;
  },
  ScreenStack: ({ children }: { children: ReactNode }) => <div data-stack>{children}</div>,
}));

vi.mock("../../connection/pairing-command", () => ({
  scanPairing: { kind: "scan-pairing" },
  canScanPairingCode: () => harness.available,
  cancelNetworkPairing: harness.cancelNetwork,
}));

vi.mock("./PairingScanCard", async () => {
  const React = await import("react");
  return {
    PairingScanCard: (props: { readonly disabled: boolean; readonly onScanPress: () => void }) =>
      React.createElement(
        "button",
        {
          "aria-label": "Scan to connect",
          disabled: props.disabled,
          onClick: props.onScanPress,
        },
        "Tap to scan",
      ),
  };
});

vi.mock("../../state/use-atom-command", () => ({
  useAtomCommand:
    () =>
    async (input: {
      anchorTag: number;
      mountToken: string;
      requestId: string;
      copy?: Record<string, string>;
    }) => {
      harness.scanCalls.push(input);
      return harness.respond === undefined
        ? (harness.pending ?? harness.result)
        : await harness.respond(input);
    },
}));

function setup(
  onClose: () => void = () => {},
  props: {
    readonly onDevicesMayHaveChanged?: () => void;
    readonly onShowSavedMac?: () => void;
    readonly onOpenAppShareNetwork?: () => void;
    readonly inline?: boolean;
  } = {},
) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const onSaved = vi.fn();
  const render = () =>
    act(() =>
      root.render(
        <PairEnvironmentSheet
          inline={props.inline}
          onClose={onClose}
          onSaved={onSaved}
          onDevicesMayHaveChanged={props.onDevicesMayHaveChanged}
          onShowSavedMac={props.onShowSavedMac}
          onOpenAppShareNetwork={props.onOpenAppShareNetwork}
        />,
      ),
    );
  render();
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) =>
        candidate.textContent === label || candidate.getAttribute("aria-label") === label,
    ) ?? null;
  return {
    container,
    onSaved,
    button,
    // The parent renders again while a dismissal settles, before it unmounts.
    rerender: render,
    open: () => harness.formSheetOpen.at(-1),
    press: async (label: string) => {
      const target = button(label);
      if (target === null) throw new Error(`No button ${label}`);
      await act(async () => {
        target.click();
      });
    },
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

const paired = {
  _tag: "Success",
  value: { status: "saved", macId: "0123456789ABCDEF" },
};

afterEach(() => {
  harness.hinge = false;
  harness.available = false;
  harness.local = false;
  harness.present.mockReset();
  harness.cancel.mockReset();
  harness.cancelNetwork.mockReset();
  harness.savedRows = [];
  harness.forget.mockReset();
  dialog.confirm.mockReset();
  dialog.alert.mockReset();
  takeSavedMacIntent();
  harness.discovery.listeners.length = 0;
  harness.discovery.token = "";
  harness.discovery.starts = 0;
  harness.discovery.stop.mockReset();
  harness.anchorTag = null;
  harness.anchorTestIDs.length = 0;
  harness.scanCalls.length = 0;
  harness.result = undefined;
  harness.pending = undefined;
  harness.respond = undefined;
  harness.sheetDismissDisabled.length = 0;
  harness.formSheetOpen.length = 0;
  harness.right = 0;
  harness.formSheet = null;
  harness.focused = true;
  harness.blurListeners.length = 0;
  harness.window = { width: 390, height: 844 };
  harness.regions = [];
  harness.pageModal = false;
  harness.pageEscape = null;
});

it("has no text ingress and shows neutral unavailable copy when the capability is absent", async () => {
  const closed = vi.fn();
  using sheet = setup(closed);
  expect(sheet.container.querySelector("input, textarea")).toBeNull();
  expect(
    Array.from(sheet.container.querySelectorAll("button"), (button) => button.textContent),
  ).toEqual(harness.platform === "android" ? ["Close"] : ["Close Add Mac"]);
  expect(sheet.text()).toContain("Pairing isn't available in this build.");
  expect(sheet.text()).not.toContain("Scan");
  if (harness.platform === "android") {
    expect(sheet.text()).toContain("Add Mac");
    await sheet.press("Close");
    expect(sheet.container.querySelector('[data-open="false"]')).not.toBeNull();
    expect(closed).not.toHaveBeenCalled();
  }
});

it("on the Duo the pairing sheet has one native header Close and no sheet rail", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  harness.right = 47;
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  // One native host, one Close, and no second full-height glass column.
  expect(sheet.container.querySelectorAll("[data-open]")).toHaveLength(1);
  expect(sheet.container.querySelector('[data-testid="sheet-duo-rail"]')).toBeNull();
  const closes = [
    ...sheet.container.querySelectorAll<HTMLButtonElement>(
      '[data-native-header] button[aria-label="Close Add Mac"]',
    ),
  ];
  expect(closes).toHaveLength(1);
  expect(closes[0]!.dataset.identifier).toMatch(/^app-sheet-close-/);
  // A 47 pt window inset reserves nothing in the floating sheet's body.
  const scroll = sheet.container.querySelector("[data-scroll]")!;
  expect((scroll.parentElement as HTMLElement).style.marginRight).toBe("");

  await act(async () => closes[0]!.click());
  // The request owns the dismissal synchronously: the action is spent and the
  // sheet is already closing while the native completion is held.
  expect(
    sheet.container.querySelector<HTMLButtonElement>(
      '[data-native-header] button[aria-label="Close Add Mac"]',
    )!.disabled,
  ).toBe(true);
  expect(sheet.container.querySelector('[data-open="false"]')).not.toBeNull();
  expect(sheet.container.querySelector('[data-open="true"]')).toBeNull();

  // Find and Scan cannot start behind the held dismissal, even through their
  // raw handlers rather than the disabled buttons.
  const rawClick = (target: HTMLElement) => {
    const key = Object.keys(target).find((candidate) => candidate.startsWith("__reactProps$"));
    return (target as unknown as Record<string, { onClick?: () => void }>)[key!]?.onClick;
  };
  await act(async () => rawClick(sheet.button("Find nearby Macs")!)!());
  await act(async () => rawClick(sheet.button("Scan to connect")!)!());
  expect(harness.present).not.toHaveBeenCalled();
  expect(harness.scanCalls).toHaveLength(0);

  // Deliver the native completion through both callbacks: the parent hears once.
  await act(async () => harness.formSheet?.onNativeDismiss?.());
  await act(async () => harness.formSheet?.onDismiss?.());
  expect(closed).toBe(1);
});

it("on the Duo the pairing form is one page, never a sheet across the fold", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  harness.window = { width: 951, height: 669 };
  harness.regions = [{ kind: "division", x: 455.5, y: 0, width: 40, height: 669 }];
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  let closed = 0;
  using page = setup(
    () => {
      closed += 1;
    },
    { inline: true },
  );
  // No native sheet host at all: the form is a page of the window.
  expect(harness.formSheetOpen).toHaveLength(0);
  const card = page.container.querySelector<HTMLElement>('[data-testid="pair-environment-card"]')!;
  expect(card.style.left).toBe("0px");
  expect(card.style.top).toBe("0px");
  expect(card.style.width).toBe("455.5px");
  expect(card.style.height).toBe("669px");
  // The page is the modal, as the native sheet was.
  expect(harness.pageModal).toBe(true);
  // The leading page never reaches the rail, so the header keeps its width.
  expect(
    page.container.querySelector<HTMLElement>('[data-testid="pair-environment-header"]')!.style
      .marginRight,
  ).toBe("0px");
  // The form is live in the page, and Close retires the request.
  expect(page.text()).toContain("Pair over Wi-Fi");
  await page.press("Close");
  expect(closed).toBe(1);
});

it("the Duo page keeps the sheet's VoiceOver escape", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  harness.window = { width: 951, height: 669 };
  harness.regions = [{ kind: "division", x: 455.5, y: 0, width: 40, height: 669 }];
  let closed = 0;
  using page = setup(
    () => {
      closed += 1;
    },
    { inline: true },
  );
  expect(harness.pageModal).toBe(true);
  expect(page.container.querySelector('[data-testid="pair-environment-card"]')).not.toBeNull();
  await act(async () => harness.pageEscape?.());
  expect(closed).toBe(1);
});

it("inline with no active fold keeps the sheet on open flat and the cover", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  for (const window of [
    { width: 951, height: 669 },
    { width: 466, height: 678 },
  ]) {
    harness.window = window;
    const hosts = harness.formSheetOpen.length;
    const sheet = setup(undefined, { inline: true });
    // A hinge with no division is not a fold: the sheet is already one page.
    expect(harness.formSheetOpen).toHaveLength(hosts + 1);
    expect(sheet.container.querySelector('[data-testid="pair-environment-card"]')).toBeNull();
    // The sheet keeps its own right safe area: no rail reservation is claimed.
    expect(
      sheet.container.querySelector("[data-scroll]")?.getAttribute("data-duo-rail-reserved"),
    ).toBeNull();
    await act(async () => sheet[Symbol.dispose]());
  }
});

it("in the laptop pose the pairing page stays in the half above the fold", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  harness.window = { width: 669, height: 951 };
  harness.regions = [{ kind: "division", x: 0, y: 455.5, width: 669, height: 40 }];
  harness.local = true;
  harness.anchorTag = 42;
  using page = setup(undefined, { inline: true });
  const card = page.container.querySelector<HTMLElement>('[data-testid="pair-environment-card"]')!;
  expect(card.style.top).toBe("0px");
  expect(card.style.width).toBe("669px");
  // The keyboard has the lower page; nothing here reaches it.
  expect(card.style.height).toBe("455.5px");
  // The page spans the window, so the header clears the full-height rail.
  expect(
    page.container.querySelector<HTMLElement>('[data-testid="pair-environment-header"]')!.style
      .marginRight,
  ).toBe("56px");
});

it("starts only the native local chooser on Find and retires its exact request on dismissal", async () => {
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  const closed = vi.fn();
  const result = { status: "saved", macId: "0123456789ABCDEF" };
  harness.present.mockResolvedValueOnce(result);
  using sheet = setup(closed);
  const dialog = sheet.container.querySelector('[data-open="true"]');
  expect(dialog).not.toBeNull();
  expect(dialog?.querySelectorAll("[data-stack], [data-native-header]").length).toBe(
    harness.platform === "android" ? 0 : 2,
  );
  expect(harness.present).not.toHaveBeenCalled();
  expect(Boolean(sheet.button("Scan to connect"))).toBe(true);
  await sheet.press("Find nearby Macs");
  const request = harness.present.mock.calls[0]![0];
  expect(Object.keys(request).sort()).toEqual(["anchorTag", "copy", "mountToken", "requestId"]);
  expect(request.anchorTag).toBe(42);
  expect(request.mountToken).toBe(harness.anchorTestIDs.at(-1));
  expect(Object.keys(request.copy).sort()).toEqual([
    "accept",
    "cancel",
    "choose",
    "code",
    "codeSubmit",
    "compare",
    "decline",
    "discovering",
    "permission",
    "scan",
    "unconfirmed",
    "unverified",
    "waiting",
  ]);
  // The empty native chooser explains discovery and how to make the Mac visible.
  expect(request.copy.discovering).toContain("Pair Device");
  expect(sheet.onSaved).toHaveBeenCalledOnce();
  // The save closes through the native dismissal, then the parent hears once.
  expect(closed).not.toHaveBeenCalled();
  await act(async () => harness.formSheet!.onDismiss!());
  expect(closed).toHaveBeenCalledOnce();
  expect(harness.scanCalls).toHaveLength(0);
  let settle!: (value: unknown) => void;
  harness.present.mockReturnValueOnce(
    new Promise((resolve) => {
      settle = resolve;
    }),
  );
  const held = setup(closed);
  await held.press("Find nearby Macs");
  expect(harness.sheetDismissDisabled.at(-1)).toBe(true);
  if (harness.platform === "android") expect(held.button("Close")?.disabled).toBe(true);
  held[Symbol.dispose]();
  expect(harness.cancel).toHaveBeenCalledExactlyOnceWith(
    harness.present.mock.calls[1]![0].requestId,
  );
  await act(async () => settle(result));
  expect(held.onSaved).not.toHaveBeenCalled();
  expect(closed).toHaveBeenCalledOnce();
});

const networkTest = it;

const discoveryTest = it.runIf(harness.platform === "ios");

discoveryTest("keeps nearby discovery inside the Add Mac flow as unverified information", () => {
  harness.local = true;
  harness.anchorTag = 42;
  using sheet = setup();
  expect(sheet.text()).toContain("Nearby Macs");
  act(() => {
    for (const listener of harness.discovery.listeners.slice()) {
      listener({
        token: harness.discovery.token,
        phase: "ready",
        names: ["AppShare on Mac Studio"],
        unnamedCount: 0,
      });
    }
  });
  expect(sheet.text()).toContain("Mac Studio");
  expect(sheet.text()).toContain("Nearby names are unverified");
  // Discovery adds no second pairing route: the existing controls still own pairing.
  expect(
    Array.from(
      sheet.container.querySelectorAll("[data-scroll] button"),
      (button) => button.textContent,
    ),
  ).toEqual(["Find nearby Macs"]);
});

it("keeps Scan Mac QR as its own scanner path", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.pending = new Promise(() => {});
  using sheet = setup();
  expect(sheet.button("Scan to connect")).not.toBeNull();
  await sheet.press("Scan to connect");
  expect(harness.scanCalls).toHaveLength(1);
  expect(harness.present).not.toHaveBeenCalled();
});

discoveryTest("releases nearby discovery when the sheet starts closing", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  using _sheet = setup();
  expect(harness.discovery.listeners.length).toBeGreaterThan(0);
  // The sheet stays mounted through its dismissal animation; discovery must
  // stop at the close boundary, not when the parent finally unmounts it.
  await act(async () => harness.formSheet!.onDismiss!());
  expect(harness.discovery.listeners).toHaveLength(0);
});

networkTest(
  "has no text ingress and hides Scan until the anchor reports an exact int32 tag",
  () => {
    harness.available = true;
    for (const tag of [null, 0, -1, 1.5, 2 ** 31, true, "5"]) {
      harness.anchorTag = tag;
      using sheet = setup();
      expect(sheet.container.querySelector("input, textarea")).toBeNull();
      expect(sheet.button("Scan to connect"), String(tag)).toBeNull();
    }
    harness.anchorTag = 42;
    using sheet = setup();
    expect(sheet.button("Scan to connect")).not.toBeNull();
  },
);

networkTest(
  "sends the mounted tag once, disables dismissal while pending and closes on success",
  async () => {
    harness.available = true;
    harness.anchorTag = 42;
    let resolve!: (value: unknown) => void;
    harness.pending = new Promise((done) => {
      resolve = done;
    });
    let closed = 0;
    using sheet = setup(() => {
      closed += 1;
    });
    await act(async () => {
      sheet.button("Scan to connect")?.click();
    });
    expect(harness.scanCalls).toEqual([
      {
        anchorTag: 42,
        mountToken: expect.any(String),
        requestId: expect.any(String),
        copy: expect.objectContaining({
          screenTitle: "Pair a Mac",
          failedBody: "Pairing didn't finish. Tap Done and reopen the scanner.",
        }),
      },
    ]);
    // The token the command names is the one the mounted view carries.
    expect(harness.anchorTestIDs.at(-1)).toBe(harness.scanCalls[0]!.mountToken);
    expect(harness.sheetDismissDisabled.at(-1)).toBe(true);

    await act(async () => {
      resolve(paired);
      await harness.pending;
    });
    expect(sheet.onSaved).toHaveBeenCalledExactlyOnceWith();
    // Saved, then closed through the native dismissal.
    expect(closed).toBe(0);
    expect(harness.sheetDismissDisabled.at(-1)).toBe(false);
    await act(async () => harness.formSheet!.onDismiss!());
    expect(closed).toBe(1);
  },
);

networkTest("guards two presses in one frame synchronously, before state re-renders", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.pending = new Promise(() => {});
  using sheet = setup();
  const target = sheet.button("Scan to connect")!;
  // The React props handler, called twice without a render in between: this is
  // the window the state-based disabled flag cannot cover.
  const propsKey = Object.keys(target).find((key) => key.startsWith("__reactProps$"));
  const onClick = (target as unknown as Record<string, { onClick: () => void }>)[propsKey!]!
    .onClick;
  await act(async () => {
    onClick();
    onClick();
  });
  expect(harness.scanCalls).toHaveLength(1);
});

networkTest("shows fixed anchor copy and never the native code", async () => {
  const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
    (module) => module.AppShareConnection,
  );
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = {
    _tag: "Failure",
    cause: Cause.fail(
      new AppShareError({ op: "scanAndPair", code: "anchor-unavailable", detail: "native text" }),
    ),
  };
  using sheet = setup();
  await sheet.press("Scan to connect");
  expect(sheet.text()).toContain("Couldn't open the scanner here. Try again.");
  expect(sheet.text()).not.toContain("anchor-unavailable");
  expect(sheet.text()).not.toContain("native text");
  expect(sheet.onSaved).not.toHaveBeenCalled();
});

networkTest(
  "asks the parent to reload Devices when the Mac may already trust this phone",
  async () => {
    const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
      (module) => module.AppShareConnection,
    );
    const Cause = await import("effect/Cause");
    harness.available = true;
    harness.anchorTag = 42;
    harness.result = {
      _tag: "Failure",
      cause: Cause.fail(
        new AppShareError({ op: "scanAndPair", code: "unconfirmed", detail: "native text" }),
      ),
    };
    const changed = vi.fn();
    using sheet = setup(() => {}, { onDevicesMayHaveChanged: changed });
    await sheet.press("Scan to connect");
    // The Mac may already list this phone: the saved list is re-read, not trusted as is.
    expect(changed).toHaveBeenCalledOnce();
    expect(sheet.text()).toContain("Check your Mac");
    expect(sheet.text()).not.toContain("unconfirmed");
  },
);

networkTest("shows one wording for a saved or stale Mac on Find and Scan", async () => {
  const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
    (module) => module.AppShareConnection,
  );
  const Cause = await import("effect/Cause");
  harness.local = true;
  harness.available = true;
  harness.anchorTag = 42;
  for (const code of ["duplicate", "re-pair-required"] as const) {
    const label = code === "duplicate" ? "Show Saved Mac" : "Forget Old Pairing";
    const other = code === "duplicate" ? "Forget Old Pairing" : "Show Saved Mac";
    harness.present.mockResolvedValueOnce({ status: "failed", code });
    const found = setup();
    await found.press("Find nearby Macs");
    expect(found.text()).toContain(appSharePairingErrorText(code)!);
    expect(found.text()).not.toContain(code);
    expect(found.button(label)).not.toBeNull();
    expect(found.button(other)).toBeNull();
    found[Symbol.dispose]();

    harness.result = {
      _tag: "Failure",
      cause: Cause.fail(new AppShareError({ op: "scanAndPair", code, detail: "native text" })),
    };
    using scanned = setup();
    await scanned.press("Scan to connect");
    expect(scanned.text()).toContain(appSharePairingErrorText(code)!);
    expect(scanned.text()).not.toContain(code);
    expect(scanned.text()).not.toContain("native text");
    expect(scanned.button(label)).not.toBeNull();
    expect(scanned.button(other)).toBeNull();
  }
});

networkTest(
  "refused and unknown scan errors show fixed copy with no action or raw code",
  async () => {
    const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
      (module) => module.AppShareConnection,
    );
    const Cause = await import("effect/Cause");
    harness.available = true;
    harness.anchorTag = 42;
    const cases = [
      {
        code: "refused",
        text: "Your Mac refused the pairing. Try again.",
      },
      {
        code: "something-native",
        text: "Pairing didn't finish. Try again.",
      },
    ] as const;
    for (const { code, text } of cases) {
      harness.result = {
        _tag: "Failure",
        cause: Cause.fail(new AppShareError({ op: "scanAndPair", code, detail: "native text" })),
      };
      using sheet = setup();
      await sheet.press("Scan to connect");
      expect(sheet.text(), code).toContain(text);
      expect(sheet.text(), code).not.toContain("native text");
      if (code !== "refused") expect(sheet.text(), code).not.toContain(code);
      expect(sheet.button("Show Saved Mac"), code).toBeNull();
      expect(sheet.button("Forget Old Pairing"), code).toBeNull();
    }
  },
);

networkTest("Show Saved Mac closes the sheet and selects the saved Mac", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  harness.savedRows = [
    {
      macId: "0123456789ABCDEF",
      name: "Mac Studio",
      source: "wifi",
      state: "saved",
      revision: "r1",
    },
  ];
  harness.present.mockResolvedValueOnce({ status: "failed", code: "duplicate" });
  const shown = vi.fn();
  using sheet = setup(() => {}, { onShowSavedMac: shown });
  await sheet.press("Find nearby Macs");
  await sheet.press("Show Saved Mac");
  expect(shown).toHaveBeenCalledOnce();
  expect(takeSavedMacIntent()).toEqual({
    kind: "show",
    macId: "0123456789ABCDEF",
    revision: "r1",
  });
  // The sheet retires itself; the native dismissal reports the close.
  expect(sheet.open()).toBe(false);
});

networkTest(
  "Show Saved Mac opens Saved Macs without guessing when the row is ambiguous",
  async () => {
    harness.local = true;
    harness.anchorTag = 42;
    harness.savedRows = [
      {
        macId: "0123456789ABCDEF",
        name: "Mac Studio",
        source: "wifi",
        state: "saved",
        revision: "r1",
      },
      {
        macId: "ABCDEFGHJKMNPQRS",
        name: "Mac mini",
        source: "wifi",
        state: "saved",
        revision: "r2",
      },
    ];
    harness.present.mockResolvedValueOnce({ status: "failed", code: "duplicate" });
    const shown = vi.fn();
    using sheet = setup(() => {}, { onShowSavedMac: shown });
    await sheet.press("Find nearby Macs");
    await sheet.press("Show Saved Mac");
    expect(shown).toHaveBeenCalledOnce();
    expect(takeSavedMacIntent()).toBeNull();
    expect(sheet.open()).toBe(false);
  },
);

networkTest("Forget Old Pairing confirms first, and cancelling keeps the pairing", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  const retired: Row = {
    macId: "0123456789ABCDEF",
    name: "Mac Studio",
    source: "wifi",
    state: "re-pair-required",
    revision: "r1",
  };
  harness.savedRows = [retired];
  harness.forget.mockResolvedValueOnce({ status: "forgotten" });
  harness.present.mockResolvedValueOnce({ status: "failed", code: "re-pair-required" });
  const changed = vi.fn();
  using sheet = setup(() => {}, { onDevicesMayHaveChanged: changed });
  await sheet.press("Find nearby Macs");
  await sheet.press("Forget Old Pairing");
  expect(dialog.confirm).toHaveBeenCalledOnce();
  const cancelled = dialog.confirm.mock.calls[0]![0];
  cancelled.onCancel?.();
  expect(harness.forget).not.toHaveBeenCalled();
  // The error and its Mac are still there to act on.
  expect(sheet.text()).toContain(appSharePairingErrorText("re-pair-required")!);

  await sheet.press("Forget Old Pairing");
  const confirmed = dialog.confirm.mock.calls[1]![0];
  await act(async () => {
    await confirmed.onConfirm();
  });
  expect(harness.forget).toHaveBeenCalledWith(retired.macId, retired.revision);
  expect(changed).toHaveBeenCalled();
  // Forgetting the stale row returns the sheet to pairing.
  expect(sheet.text()).not.toContain(appSharePairingErrorText("re-pair-required")!);
});

networkTest("a Forget that did not finish keeps the error and reports why", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  const retired: Row = {
    macId: "0123456789ABCDEF",
    name: "Mac Studio",
    source: "wifi",
    state: "re-pair-required",
    revision: "r1",
  };
  const cases = [
    ["stale", "This pairing changed. Check Saved Macs again."],
    ["managed-elsewhere", "Manage this Mac in AppShare Network."],
    ["storage-failure", "Removal wasn’t confirmed. Check Saved Macs before trying again."],
  ] as const;
  for (const [status, text] of cases) {
    harness.savedRows = [retired];
    harness.forget.mockReset();
    harness.forget.mockResolvedValueOnce({ status });
    harness.present.mockResolvedValueOnce({ status: "failed", code: "re-pair-required" });
    using sheet = setup();
    await sheet.press("Find nearby Macs");
    await sheet.press("Forget Old Pairing");
    const confirmed = dialog.confirm.mock.calls[0]![0];
    await act(async () => {
      await confirmed.onConfirm();
    });
    expect(dialog.alert, status).toHaveBeenCalledExactlyOnceWith(
      "Couldn't forget the old pairing",
      text,
    );
    expect(sheet.text(), status).toContain(appSharePairingErrorText("re-pair-required")!);
    dialog.confirm.mockReset();
    dialog.alert.mockReset();
  }
});

networkTest("the Scan error's actions run the same saved-Mac actions", async () => {
  const { AppShareError } = await import("@t3tools/client-runtime/connection").then(
    (module) => module.AppShareConnection,
  );
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.savedRows = [
    {
      macId: "0123456789ABCDEF",
      name: "Mac Studio",
      source: "wifi",
      state: "saved",
      revision: "r1",
    },
  ];
  harness.result = {
    _tag: "Failure",
    cause: Cause.fail(
      new AppShareError({ op: "scanAndPair", code: "duplicate", detail: "native text" }),
    ),
  };
  const shown = vi.fn();
  using duplicate = setup(() => {}, { onShowSavedMac: shown });
  await duplicate.press("Scan to connect");
  await duplicate.press("Show Saved Mac");
  expect(shown).toHaveBeenCalledOnce();
  expect(takeSavedMacIntent()).toEqual({
    kind: "show",
    macId: "0123456789ABCDEF",
    revision: "r1",
  });
  expect(duplicate.open()).toBe(false);

  const retired: Row = {
    macId: "0123456789ABCDEF",
    name: "Mac Studio",
    source: "wifi",
    state: "re-pair-required",
    revision: "r1",
  };
  harness.savedRows = [retired];
  harness.forget.mockResolvedValueOnce({ status: "forgotten" });
  harness.result = {
    _tag: "Failure",
    cause: Cause.fail(
      new AppShareError({ op: "scanAndPair", code: "re-pair-required", detail: "native text" }),
    ),
  };
  using stale = setup();
  await stale.press("Scan to connect");
  await stale.press("Forget Old Pairing");
  expect(dialog.confirm).toHaveBeenCalledOnce();
  const confirmed = dialog.confirm.mock.calls[0]![0];
  await act(async () => {
    await confirmed.onConfirm();
  });
  expect(harness.forget).toHaveBeenCalledWith(retired.macId, retired.revision);
  expect(stale.text()).not.toContain(appSharePairingErrorText("re-pair-required")!);
});

networkTest("an unnameable stale Mac still has a way to Saved Macs", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  harness.present.mockResolvedValueOnce({ status: "failed", code: "re-pair-required" });
  const shown = vi.fn();
  using sheet = setup(() => {}, { onShowSavedMac: shown });
  await sheet.press("Find nearby Macs");
  await sheet.press("Forget Old Pairing");
  // Nothing to forget by name, so no confirmation: the alert itself offers the way out.
  expect(dialog.confirm).not.toHaveBeenCalled();
  const buttons = dialog.alert.mock.calls[0]![2];
  expect(buttons.map((button: { text: string }) => button.text)).toEqual([
    "Cancel",
    "Show Saved Mac",
  ]);
  // The same sentence the error, the saved row and Mirror's diagnosis show.
  expect(dialog.alert.mock.calls[0]![1]).toBe(
    "Forget the old pairing on this device, then pair again.",
  );
  await act(async () => {
    buttons[1].onPress?.();
  });
  expect(shown).toHaveBeenCalledOnce();
  expect(sheet.open()).toBe(false);
});

// Network rows exist in the iOS saved list; Android's Home list is Wi-Fi only.
it.runIf(harness.platform === "ios")(
  "a network stale Mac opens AppShare Network after the sheet closes",
  async () => {
    harness.local = true;
    harness.anchorTag = 42;
    harness.savedRows = [
      {
        macId: "0123456789ABCDEF",
        name: "Mac Studio",
        source: "network",
        state: "re-pair-required",
        revision: "r1",
      },
    ];
    harness.present.mockResolvedValueOnce({ status: "failed", code: "re-pair-required" });
    const opened = vi.fn();
    using sheet = setup(() => {}, { onOpenAppShareNetwork: opened });
    await sheet.press("Find nearby Macs");
    await sheet.press("Forget Old Pairing");
    const buttons = dialog.alert.mock.calls[0]![2];
    expect(buttons.map((button: { text: string }) => button.text)).toEqual([
      "Cancel",
      "Open AppShare Network",
    ]);
    await act(async () => {
      buttons[1].onPress?.();
    });
    // The native sheet dismisses first; the network screen opens after it.
    expect(opened).not.toHaveBeenCalled();
    await act(async () => harness.formSheet!.onDismiss!());
    expect(opened).toHaveBeenCalledOnce();
  },
);

networkTest("does not let a stale completion dismiss a newer sheet", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  const held: Array<(value: unknown) => void> = [];
  harness.respond = () =>
    new Promise((resolve) => {
      held.push(resolve);
    });
  let closedA = 0;
  let closedB = 0;
  const a = setup(() => {
    closedA += 1;
  });
  await act(async () => {
    a.button("Scan to connect")?.click();
  });
  // The first mount disappears while its scan is held.
  a[Symbol.dispose]();
  const b = setup(() => {
    closedB += 1;
  });
  await act(async () => {
    b.button("Scan to connect")?.click();
  });
  await act(async () => {
    held[0]!(paired);
  });
  expect(a.onSaved).not.toHaveBeenCalled();
  expect(closedA).toBe(0);
  expect(closedB).toBe(0);
  await act(async () => {
    held[1]!(paired);
  });
  // The newer sheet closes through its native dismissal, not by unmounting.
  expect(closedB).toBe(0);
  await act(async () => harness.formSheet!.onDismiss!());
  expect(closedB).toBe(1);
  b[Symbol.dispose]();
});

networkTest("hands the scanner the permission copy it can translate", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  // Hold the native presentation open: this checks what was sent, not how it ended.
  harness.pending = new Promise(() => {});
  using sheet = setup();
  await sheet.press("Scan to connect");
  expect(harness.scanCalls).toHaveLength(1);
  expect(harness.scanCalls[0]!.copy).toMatchObject({
    permission: "Allow camera access to scan your Mac’s QR code.",
    allowCamera: "Allow Camera",
    cameraPermission: "Allow camera access in Settings, then reopen the scanner.",
    openSettings: "Open Settings",
    // States the native default used to keep in English.
    notDeterminedTitle: "Allow Camera to scan the pairing code on your Mac.",
    restrictedTitle: "Camera is restricted on this device.",
    waitingForMac: "Waiting for your Mac…",
    failedTitle: "Pairing failed.",
    succeededTitle: "Paired.",
  });
});

it("blur and refocus cannot revive a held presentation", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  let settle!: (value: unknown) => void;
  harness.present.mockReturnValueOnce(
    new Promise((resolve) => {
      settle = resolve;
    }),
  );
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  await sheet.press("Find nearby Macs");
  expect(harness.present).toHaveBeenCalledOnce();
  // The route leaves and comes back while the native chooser is still held.
  await act(async () => {
    for (const listener of harness.blurListeners.slice()) listener();
  });
  harness.focused = true;
  expect(harness.cancel).toHaveBeenCalledOnce();
  // The held reply lands on the retired presentation, not on the refocused one.
  await act(async () => settle({ status: "saved", macId: "0123456789ABCDEF" }));
  expect(sheet.onSaved).not.toHaveBeenCalled();
  expect(closed).toBe(0);
});

// The Add Mac exit contract: however the presentation ends, the sheet retires
// its open state first, the parent hears exactly once, and nothing re-presents
// it. These run on both platforms; the Duo's Close is a separate case below.

it("a native dismissal retires Add Mac so a re-render cannot re-present it", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  expect(sheet.open()).toBe(true);
  // Hardware Back (Android) and the swipe or backdrop (iOS) complete the
  // native presentation before the event reaches JS.
  await act(async () => harness.formSheet!.onNativeDismiss!());
  expect(closed).toBe(1);
  // The parent renders again while it processes the close, before unmounting.
  sheet.rerender();
  // The presentation is gone: the next render must not ask for it again.
  expect(sheet.open()).toBe(false);
  // A late programmatic completion of the same dismissal is not a second close.
  await act(async () => harness.formSheet!.onDismiss!());
  expect(closed).toBe(1);
});

it("a successful add dismisses Add Mac natively before the parent closes it", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  harness.present.mockResolvedValueOnce({ status: "saved", macId: "0123456789ABCDEF" });
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  await sheet.press("Find nearby Macs");
  expect(sheet.onSaved).toHaveBeenCalledOnce();
  // The Mac is saved, but the sheet is still presented: it closes itself and
  // the parent hears only once the dismissal completes.
  expect(closed).toBe(0);
  expect(sheet.open()).toBe(false);
  await act(async () => harness.formSheet!.onDismiss!());
  expect(closed).toBe(1);
});

it("cancel and backgrounding keep Add Mac open", async () => {
  harness.local = true;
  harness.anchorTag = 42;
  harness.present.mockResolvedValueOnce({ status: "cancelled" });
  let closed = 0;
  using sheet = setup(() => {
    closed += 1;
  });
  await sheet.press("Find nearby Macs");
  expect(closed).toBe(0);
  expect(sheet.open()).toBe(true);
  // Leaving and returning to the app neither closes nor re-presents it.
  await act(async () => {
    for (const listener of harness.appState.listeners.slice()) listener("background");
  });
  await act(async () => {
    for (const listener of harness.appState.listeners.slice()) listener("active");
  });
  expect(closed).toBe(0);
  expect(sheet.open()).toBe(true);
});

it("Close retires Add Mac exactly once on Android, iOS and the Duo", async () => {
  // On iOS the Duo keeps Close in the native header; elsewhere it is the same
  // header action through the sheet's own close.
  for (const hinge of harness.platform === "android" ? [false] : [false, true]) {
    harness.hinge = hinge;
    let closed = 0;
    using sheet = setup(() => {
      closed += 1;
    });
    await sheet.press(harness.platform === "android" ? "Close" : "Close Add Mac");
    expect(sheet.open(), `hinge=${hinge}`).toBe(false);
    expect(closed, `hinge=${hinge}`).toBe(0);
    await act(async () => harness.formSheet!.onDismiss!());
    expect(closed, `hinge=${hinge}`).toBe(1);
    // A late native completion is not a second close.
    await act(async () => harness.formSheet!.onNativeDismiss!());
    expect(closed, `hinge=${hinge}`).toBe(1);
  }
});

networkTest("stays silent on an interrupt and generic on a defect", async () => {
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Failure", cause: Cause.interrupt(0) };
  using interrupted = setup();
  await interrupted.press("Scan to connect");
  expect(interrupted.text()).not.toContain("saved");
  expect(interrupted.text()).not.toContain("didn't finish");

  harness.result = { _tag: "Failure", cause: Cause.die(new Error("boom")) };
  using defect = setup();
  await defect.press("Scan to connect");
  expect(defect.text()).toContain("Pairing didn't finish. Try again.");
  expect(defect.text()).not.toContain("boom");
});

it("leaves discovery, comparison and waiting to the native presenter, with no progress timeline", async () => {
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
  expect(sheet.container.querySelectorAll('[aria-label^="Step "]')).toHaveLength(0);
  expect(sheet.text()).toContain("Join the same Wi-Fi");
  // Find stays the only local button; comparison copy lives in the native presenter.
  expect(Array.from(sheet.container.querySelectorAll("button"), (b) => b.textContent)).toContain(
    "Find nearby Macs",
  );
  expect(sheet.text()).not.toContain("same six digits");
  await sheet.press("Find nearby Macs");
  expect(harness.present).toHaveBeenCalledOnce();
  // Launching pairing marks nothing complete in JS: the native sheet owns it now.
  expect(sheet.container.querySelectorAll('[aria-label^="Step "]')).toHaveLength(0);
  await act(async () => settle({ status: "cancelled" }));
});

it("accepts exactly the bridge copy contract and refuses an unrecognized key", async () => {
  harness.local = true;
  harness.present.mockClear();
  harness.present.mockResolvedValueOnce({ status: "cancelled" });
  const copy = {
    choose: "Choose",
    unverified: "Unverified",
    scan: "Scan",
    cancel: "Cancel",
    permission: "Permission",
    compare: "Compare",
    accept: "Accept",
    decline: "Decline",
    waiting: "Waiting",
    discovering: "Discovering",
    unconfirmed: "Unconfirmed",
    code: "6-digit code",
    codeSubmit: "Pair with Code",
  };
  const request = { anchorTag: 42, mountToken: "mount", requestId: "request" };
  await expect(home.presentHomePairing({ ...request, copy })).resolves.toEqual({
    status: "cancelled",
  });
  expect(harness.present).toHaveBeenCalledOnce();
  // One extra key is outside the contract: it is refused before native sees it.
  expect(
    await home.presentHomePairing({
      ...request,
      copy: { ...copy, future: "x" } as unknown as Copy,
    }),
  ).toEqual({ status: "failed", code: "unavailable" });
  expect(harness.present).toHaveBeenCalledOnce();
});
