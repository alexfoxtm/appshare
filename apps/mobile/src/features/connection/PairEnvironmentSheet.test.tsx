import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterAll, afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";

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
          harness.anchorTestIDs.push(props.testID);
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
    View: (props: { readonly children?: ReactNode; readonly accessibilityLabel?: string }) =>
      React.createElement("div", { "aria-label": props.accessibilityLabel }, props.children),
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
  ConnectionScrollView: ({ children }: { readonly children: ReactNode }) => <div>{children}</div>,
}));

vi.mock("uniwind", () => ({ useResolveClassNames: () => ({}) }));
vi.mock("react-native-safe-area-context", () => ({
  SafeAreaProvider: "div",
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
  SafeAreaView: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
// Not a Duo by default: the sheet keeps Close in its header (Sheet.test covers the Duo rail).
vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => (harness.hinge ? { hasHinge: true } : null),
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
  NativeHeader: () => <div data-native-header />,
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

function setup(onClose: () => void = () => {}) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const onSaved = vi.fn();
  act(() => root.render(<PairEnvironmentSheet onClose={onClose} onSaved={onSaved} />));
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) =>
        candidate.textContent === label || candidate.getAttribute("aria-label") === label,
    ) ?? null;
  return {
    container,
    onSaved,
    button,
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
});

it("has no text ingress and shows neutral unavailable copy when the capability is absent", async () => {
  const closed = vi.fn();
  using sheet = setup(closed);
  expect(sheet.container.querySelector("input, textarea")).toBeNull();
  expect(
    Array.from(sheet.container.querySelectorAll("button"), (button) => button.textContent),
  ).toEqual(harness.platform === "android" ? ["Close"] : []);
  expect(sheet.text()).toContain("Pairing isn't available in this build.");
  expect(sheet.text()).not.toContain("Scan");
  if (harness.platform === "android") {
    expect(sheet.text()).toContain("Add Mac");
    await sheet.press("Close");
    expect(sheet.container.querySelector('[data-open="false"]')).not.toBeNull();
    expect(closed).not.toHaveBeenCalled();
  }
});

it("on the Duo the pairing sheet's one Close sits on the flush edge rail", async () => {
  if (harness.platform === "android") return;
  harness.hinge = true;
  using sheet = setup();
  const rail = sheet.container.querySelector<HTMLElement>('[data-testid="sheet-duo-rail"]');
  expect(rail).not.toBeNull();
  // The rail is the flush right column: no margin, square, 8 pt from the top
  // (less the 1 pt border GlassSurface draws inside it).
  expect(rail!.style.top).toBe("0px");
  expect(rail!.style.right).toBe("0px");
  expect(rail!.style.bottom).toBe("0px");
  expect(rail!.style.width).toBe("56px");
  expect(rail!.style.borderRadius).toBe("0px");
  expect(rail!.style.paddingTop).toBe("7px");
  // One Close: the header no longer draws a second one.
  expect(
    [...rail!.querySelectorAll("button")].map((button) => button.getAttribute("aria-label")),
  ).toEqual(["Close Add Mac"]);
  expect(sheet.container.querySelectorAll('[aria-label="Close Add Mac"]')).toHaveLength(1);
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
  expect(Boolean(sheet.button("Scan AppShare Network QR"))).toBe(harness.platform === "ios");
  await sheet.press("Find nearby Macs");
  const request = harness.present.mock.calls[0]![0];
  expect(Object.keys(request).sort()).toEqual(["anchorTag", "copy", "mountToken", "requestId"]);
  expect(request.anchorTag).toBe(42);
  expect(request.mountToken).toBe(harness.anchorTestIDs.at(-1));
  expect(Object.keys(request.copy).sort()).toEqual([
    "accept",
    "cancel",
    "choose",
    "compare",
    "decline",
    "permission",
    "scan",
    "unconfirmed",
    "unverified",
    "waiting",
  ]);
  expect(sheet.onSaved).toHaveBeenCalledOnce();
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

const networkTest = it.runIf(harness.platform === "ios");

networkTest("keeps nearby discovery inside the Add Mac flow as unverified information", () => {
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
    Array.from(sheet.container.querySelectorAll("button"), (button) => button.textContent),
  ).toEqual(["Find nearby Macs"]);
});

networkTest(
  "has no text ingress and hides Scan until the anchor reports an exact int32 tag",
  () => {
    harness.available = true;
    for (const tag of [null, 0, -1, 1.5, 2 ** 31, true, "5"]) {
      harness.anchorTag = tag;
      using sheet = setup();
      expect(sheet.container.querySelector("input, textarea")).toBeNull();
      expect(sheet.button("Scan AppShare Network QR"), String(tag)).toBeNull();
    }
    harness.anchorTag = 42;
    using sheet = setup();
    expect(sheet.button("Scan AppShare Network QR")).not.toBeNull();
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
      sheet.button("Scan AppShare Network QR")?.click();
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
    expect(closed).toBe(1);
    expect(harness.sheetDismissDisabled.at(-1)).toBe(false);
  },
);

networkTest("guards two presses in one frame synchronously, before state re-renders", async () => {
  harness.available = true;
  harness.anchorTag = 42;
  harness.pending = new Promise(() => {});
  using sheet = setup();
  const target = sheet.button("Scan AppShare Network QR")!;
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
  await sheet.press("Scan AppShare Network QR");
  expect(sheet.text()).toContain("Couldn't open the scanner here. Try again.");
  expect(sheet.text()).not.toContain("anchor-unavailable");
  expect(sheet.text()).not.toContain("native text");
  expect(sheet.onSaved).not.toHaveBeenCalled();
});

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
    a.button("Scan AppShare Network QR")?.click();
  });
  // The first mount disappears while its scan is held.
  a[Symbol.dispose]();
  const b = setup(() => {
    closedB += 1;
  });
  await act(async () => {
    b.button("Scan AppShare Network QR")?.click();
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
  expect(closedB).toBe(1);
  b[Symbol.dispose]();
});

networkTest("stays silent on an interrupt and generic on a defect", async () => {
  const Cause = await import("effect/Cause");
  harness.available = true;
  harness.anchorTag = 42;
  harness.result = { _tag: "Failure", cause: Cause.interrupt(0) };
  using interrupted = setup();
  await interrupted.press("Scan AppShare Network QR");
  expect(interrupted.text()).not.toContain("saved");
  expect(interrupted.text()).not.toContain("didn't finish");

  harness.result = { _tag: "Failure", cause: Cause.die(new Error("boom")) };
  using defect = setup();
  await defect.press("Scan AppShare Network QR");
  expect(defect.text()).toContain("Pairing didn't finish. Try again.");
  expect(defect.text()).not.toContain("boom");
});

it("walks Wi-Fi pairing as Find, Compare, Done and moves to Compare while the Mac is chosen", async () => {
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
  const steps = () =>
    Array.from(sheet.container.querySelectorAll('[aria-label^="Step "]'), (step) =>
      step.getAttribute("aria-label"),
    );
  expect(steps()).toEqual([
    "Step 1 of 3: Find. Now.",
    "Step 2 of 3: Compare. Next.",
    "Step 3 of 3: Done. Next.",
  ]);
  expect(sheet.text()).toContain("same six digits");
  // Steps add no second way in: Find stays the only local button.
  expect(Array.from(sheet.container.querySelectorAll("button"), (b) => b.textContent)).toContain(
    "Find nearby Macs",
  );
  await sheet.press("Find nearby Macs");
  expect(steps()).toEqual([
    "Step 1 of 3: Find. Done.",
    "Step 2 of 3: Compare. Now.",
    "Step 3 of 3: Done. Next.",
  ]);
  await act(async () => settle({ status: "cancelled" }));
});
