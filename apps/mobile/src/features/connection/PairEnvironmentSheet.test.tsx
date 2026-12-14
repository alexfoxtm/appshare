import { act } from "react";
import type { ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterAll, afterEach, expect, it, vi } from "vite-plus/test";

import { PairEnvironmentSheet } from "./PairEnvironmentSheet";
import { ConnectionsRouteScreen } from "./ConnectionsRouteScreen";

const harness = vi.hoisted(() => ({
  platform: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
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
  navigation: {
    focused: true,
    focus: [] as Array<() => void>,
    blur: [] as Array<() => void>,
  },
  reader: false,
  readerListeners: [] as Array<(enabled: boolean) => void>,
  headerClose: false,
  interactiveDismiss: false,
  nativeLifecycle: false,
  savedRenders: 0,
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
  const navigation = {
    isFocused: () => harness.navigation.focused,
    addListener: (event: string, listener: () => void) => {
      const listeners = event === "focus" ? harness.navigation.focus : harness.navigation.blur;
      listeners.push(listener);
      return () => {
        const index = listeners.indexOf(listener);
        if (index >= 0) listeners.splice(index, 1);
      };
    },
    navigate: vi.fn(),
    canGoBack: () => false,
    goBack: vi.fn(),
  };
  return { useNavigation: () => navigation, useIsFocused: () => harness.navigation.focused };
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
      addEventListener: (name: string, listener: (enabled: boolean) => void) => {
        if (name === "screenReaderChanged") harness.readerListeners.push(listener);
        return {
          remove: () => {
            const index = harness.readerListeners.indexOf(listener);
            if (index >= 0) harness.readerListeners.splice(index, 1);
          },
        };
      },
      isScreenReaderEnabled: async () => harness.reader,
    },
    Linking: { openSettings: harness.openSettings },
    Pressable: ({
      onPress,
      disabled,
      accessibilityLabel,
      children,
    }: {
      onPress: () => void;
      disabled?: boolean;
      accessibilityLabel?: string;
      children: ReactNode;
    }) => (
      <button aria-label={accessibilityLabel} disabled={disabled} onClick={onPress}>
        {children}
      </button>
    ),
    TextInput: (props: {
      readonly value?: string;
      readonly onChangeText?: (text: string) => void;
    }) => (
      <input value={props.value} onChange={(event) => props.onChangeText?.(event.target.value)} />
    ),
    View: (props: { readonly children?: ReactNode }) =>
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
  SafeAreaView: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  useSafeAreaInsets: () => ({ top: 0, bottom: 0, left: 0, right: 0 }),
}));
vi.mock("../../native/StackHeader", () => ({ nativeHeaderScrollEdgeEffects: () => undefined }));
vi.mock("../../native/ThemedScreenStack", () => ({
  NativeScreen: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  NativeHeader: (props: {
    readonly title?: string;
    readonly headerRightBarButtonItems?: ReadonlyArray<{
      readonly identifier?: string;
      readonly accessibilityLabel?: string;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }>;
  }) => (
    <div data-native-header>
      {harness.headerClose
        ? props.headerRightBarButtonItems?.map((item) => (
            <button
              key={item.identifier}
              aria-label={item.accessibilityLabel}
              disabled={item.disabled}
              onClick={item.onPress}
            >
              {item.accessibilityLabel}
            </button>
          ))
        : null}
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
    onWillDisappear?: () => void;
    onDidAppear?: () => void;
    onDidDisappear?: () => void;
  }) => {
    harness.sheetDismissDisabled.push(props.preventNativeDismiss);
    return (
      <div data-open={props.isOpen}>
        {harness.nativeLifecycle ? (
          <>
            <button onClick={props.onWillDisappear}>Will disappear</button>
            <button onClick={props.onDidAppear}>Did appear</button>
            <button onClick={props.onDidDisappear}>Did disappear</button>
          </>
        ) : null}
        {harness.interactiveDismiss ? (
          <>
            <button onClick={props.onNativeDismiss}>Dismiss natively</button>
            <button onClick={props.onDismiss}>Finish dismissal</button>
          </>
        ) : null}
        {props.children}
      </div>
    );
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

// The Devices screen owns the sheet. These stand in for the sections around it
// so the test can watch the Add Mac transition and the Saved Macs section.
vi.mock("./SavedMacMirrorSection", async () => {
  const React = await import("react");
  return {
    SavedMacMirrorSection: () => {
      harness.savedRenders += 1;
      return React.createElement("div", { "data-saved-macs": true }, "Saved Macs");
    },
  };
});
vi.mock("./DeviceNavigation", async () => {
  const React = await import("react");
  return { ConnectionsTabBar: () => React.createElement("div", { "data-tab-bar": true }) };
});
vi.mock("./LocalEnvironmentList", () => ({ LocalEnvironmentList: () => null }));
vi.mock("./LinkedEnvironmentsSection", () => ({ LinkedEnvironmentsSection: () => null }));
vi.mock("./LinkSeveralEnvironments", () => ({ LinkSeveralEnvironmentsAction: () => null }));
vi.mock("../../state/use-remote-environment-registry", () => ({
  useRemoteConnections: () => ({
    connectedEnvironments: [],
    onReconnectEnvironment: vi.fn(),
    onRemoveEnvironmentPress: vi.fn(),
    onSetEnvironmentEnabled: vi.fn(),
    onSetEnvironmentPinned: vi.fn(),
    onUpdateEnvironment: vi.fn(),
  }),
}));
vi.mock("./useDevicePreferences", () => ({
  useDevicePreferences: () => ({
    layout: "list",
    toggleLayout: vi.fn(),
    favorites: new Set<string>(),
    toggleFavorite: vi.fn(),
    reconcileFavorites: vi.fn(),
  }),
}));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "light" }),
}));
vi.mock("react-native-svg", async () => {
  const React = await import("react");
  const Svg = (props: { readonly children?: ReactNode }) =>
    React.createElement("svg", null, props.children);
  return { default: Svg, Svg, Circle: () => null, Path: () => null };
});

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
  harness.available = false;
  harness.local = false;
  harness.present.mockReset();
  harness.cancel.mockReset();
  harness.cancelNetwork.mockReset();
  harness.access = "unknown";
  harness.navigation.focused = true;
  harness.navigation.focus.length = 0;
  harness.navigation.blur.length = 0;
  harness.reader = false;
  harness.readerListeners.length = 0;
  harness.headerClose = false;
  harness.interactiveDismiss = false;
  harness.nativeLifecycle = false;
  harness.savedRenders = 0;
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
    for (const listener of [...harness.discovery.listeners]) {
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
  "starts discovery once when Add Mac opens and releases it on close and re-entry",
  () => {
    harness.local = true;
    const first = setup();
    expect(harness.discovery.starts).toBe(1);
    expect(harness.discovery.listeners).toHaveLength(1);
    const firstToken = harness.discovery.token;

    // Closing the sheet unmounts it; the native observation must go with it.
    first[Symbol.dispose]();
    expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
    expect(harness.discovery.listeners).toHaveLength(0);

    const second = setup();
    expect(harness.discovery.starts).toBe(2);
    // Re-entry owns exactly one listener: the closed sheet left none behind.
    expect(harness.discovery.listeners).toHaveLength(1);
    const secondToken = harness.discovery.token;
    second[Symbol.dispose]();
    expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
    expect(harness.discovery.stop).toHaveBeenLastCalledWith(secondToken);
  },
);

networkTest("shows the denied help and releases discovery when a denied sheet closes", () => {
  harness.local = true;
  harness.access = "unknown";
  const sheet = setup();
  act(() => {
    for (const listener of [...harness.discovery.listeners]) {
      listener({
        token: harness.discovery.token,
        phase: "policyDenied",
        names: [],
        unnamedCount: 0,
      });
    }
  });
  expect(sheet.text()).toContain("In Settings, turn on Local Network for AppShare");
  expect(sheet.button("Open Settings")).not.toBeNull();
  const token = harness.discovery.token;

  sheet[Symbol.dispose]();
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(token);
  expect(harness.discovery.listeners).toHaveLength(0);
});

networkTest("the Devices screen opens Add Mac and owns discovery across close and re-entry", () => {
  harness.local = true;
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<ConnectionsRouteScreen />));
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) =>
        candidate.textContent === label || candidate.getAttribute("aria-label") === label,
    ) ?? null;

  // The Devices screen shows saved Macs and starts no discovery by itself.
  expect(container.querySelector("[data-saved-macs]")).not.toBeNull();
  expect(harness.discovery.starts).toBe(0);

  act(() => button("Add Mac")?.click());
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.listeners).toHaveLength(1);
  expect(container.querySelector("[data-saved-macs]")).toBeNull();
  const firstToken = harness.discovery.token;

  // The screen's blur handler closes the sheet; the native observation goes
  // with it, and Saved Macs are back on the Devices screen.
  act(() => {
    for (const listener of [...harness.navigation.blur]) listener();
  });
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
  expect(container.querySelector("[data-saved-macs]")).not.toBeNull();

  act(() => button("Add Mac")?.click());
  expect(harness.discovery.starts).toBe(2);
  // Re-entry still owns exactly one listener.
  expect(harness.discovery.listeners).toHaveLength(1);
  const secondToken = harness.discovery.token;
  act(() => root.unmount());
  expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(secondToken);
});

networkTest(
  "disposes the exact browse token at dismiss start and never announces afterwards",
  async () => {
    harness.local = true;
    harness.reader = true;
    harness.anchorTag = 42;
    const sheet = setup();
    await act(async () => {});
    act(() => {
      for (const listener of [...harness.discovery.listeners]) {
        listener({
          token: harness.discovery.token,
          phase: "ready",
          names: ["AppShare on Mac Studio"],
          unnamedCount: 0,
        });
      }
    });
    expect(harness.announce).toHaveBeenCalledTimes(1);
    const token = harness.discovery.token;
    const stale = harness.discovery.listeners[0]!;

    // Dismissal starts with blur, while the sheet content is still mounted.
    act(() => {
      for (const listener of [...harness.navigation.blur]) listener();
    });
    expect(sheet.button("Find nearby Macs")).not.toBeNull();
    expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(token);
    expect(harness.discovery.listeners).toHaveLength(0);

    // A callback from the closed browse cannot repaint or announce.
    act(() => {
      stale({ token, phase: "policyDenied", names: [], unnamedCount: 0 });
    });
    expect(sheet.text()).not.toContain("Local Network access is blocked");
    expect(harness.announce).toHaveBeenCalledTimes(1);
    expect(harness.discovery.starts).toBe(1);

    // The dismissal completes later and must not release anything twice.
    sheet[Symbol.dispose]();
    expect(harness.discovery.stop).toHaveBeenCalledTimes(1);
  },
);

networkTest("drops a late callback from a closed or previous session", () => {
  harness.local = true;
  const first = setup();
  const firstToken = harness.discovery.token;
  const firstListener = harness.discovery.listeners[0]!;
  act(() => {
    firstListener({
      token: firstToken,
      phase: "ready",
      names: ["AppShare on Mac Studio"],
      unnamedCount: 0,
    });
  });
  expect(first.text()).toContain("Mac Studio");
  first[Symbol.dispose]();

  // A callback after close changes nothing and starts no second browse.
  act(() => {
    firstListener({ token: firstToken, phase: "policyDenied", names: [], unnamedCount: 0 });
  });
  expect(harness.discovery.starts).toBe(1);

  const second = setup();
  const secondToken = harness.discovery.token;
  act(() => {
    for (const listener of [...harness.discovery.listeners]) {
      listener({
        token: secondToken,
        phase: "ready",
        names: ["AppShare on Mac mini"],
        unnamedCount: 0,
      });
    }
  });
  expect(second.text()).toContain("Mac mini");
  expect(second.text()).not.toContain("Mac Studio");

  // The old browse cannot repaint the new session, even with its token.
  act(() => {
    firstListener({ token: firstToken, phase: "policyDenied", names: [], unnamedCount: 0 });
    firstListener({ token: secondToken, phase: "policyDenied", names: [], unnamedCount: 0 });
  });
  expect(second.text()).toContain("Mac mini");
  expect(second.text()).not.toContain("Local Network access is blocked");
  expect(harness.discovery.starts).toBe(2);
  expect(harness.discovery.listeners).toHaveLength(1);
  second[Symbol.dispose]();
});

networkTest(
  "stops the browse when the header close starts, before the dismissal completes",
  async () => {
    harness.local = true;
    harness.reader = true;
    harness.headerClose = true;
    harness.interactiveDismiss = true;
    harness.anchorTag = 42;
    const closed = vi.fn();
    const sheet = setup(closed);
    await act(async () => {});
    act(() => {
      for (const listener of [...harness.discovery.listeners]) {
        listener({
          token: harness.discovery.token,
          phase: "ready",
          names: ["AppShare on Mac Studio"],
          unnamedCount: 0,
        });
      }
    });
    expect(harness.announce).toHaveBeenCalledTimes(1);
    const token = harness.discovery.token;
    const stale = harness.discovery.listeners[0]!;

    // The header close starts the dismissal: the browse is released now, while
    // the sheet is still mounted and before its close is reported.
    await sheet.press("Close Add Mac");
    expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(token);
    expect(harness.discovery.listeners).toHaveLength(0);
    expect(closed).not.toHaveBeenCalled();
    expect(sheet.container.querySelector('[data-open="false"]')).not.toBeNull();

    // The late native callback only finishes the presentation.
    await sheet.press("Finish dismissal");
    expect(closed).toHaveBeenCalledOnce();
    expect(harness.discovery.stop).toHaveBeenCalledTimes(1);

    // A callback from the closed browse cannot repaint, announce or crash.
    act(() => {
      stale({ token, phase: "policyDenied", names: [], unnamedCount: 0 });
    });
    expect(sheet.text()).not.toContain("Local Network access is blocked");
    expect(harness.announce).toHaveBeenCalledTimes(1);
    sheet[Symbol.dispose]();
  },
);

networkTest("stops the browse on an interactive dismiss and drops its late events", async () => {
  harness.local = true;
  harness.reader = true;
  harness.interactiveDismiss = true;
  harness.anchorTag = 42;
  const closed = vi.fn();
  const sheet = setup(closed);
  await act(async () => {});
  act(() => {
    for (const listener of [...harness.discovery.listeners]) {
      listener({
        token: harness.discovery.token,
        phase: "ready",
        names: ["AppShare on Mac Studio"],
        unnamedCount: 0,
      });
    }
  });
  expect(harness.announce).toHaveBeenCalledTimes(1);
  const token = harness.discovery.token;
  const stale = harness.discovery.listeners[0]!;

  // The native dismiss callback is the close boundary. The presentation can
  // still be mounted when it arrives, so the browse must be released here.
  await sheet.press("Dismiss natively");
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(token);
  expect(harness.discovery.listeners).toHaveLength(0);
  expect(closed).toHaveBeenCalledOnce();

  act(() => {
    stale({ token, phase: "policyDenied", names: [], unnamedCount: 0 });
  });
  expect(sheet.text()).not.toContain("Local Network access is blocked");
  expect(harness.announce).toHaveBeenCalledTimes(1);
  sheet[Symbol.dispose]();
});

networkTest("dismisses Add Mac from the header and re-enters with one browse", async () => {
  harness.local = true;
  harness.reader = true;
  harness.headerClose = true;
  harness.interactiveDismiss = true;
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<ConnectionsRouteScreen />));
  const button = (label: string) =>
    [...container.querySelectorAll("button")].find(
      (candidate) =>
        candidate.textContent === label || candidate.getAttribute("aria-label") === label,
    ) ?? null;

  act(() => button("Add Mac")?.click());
  await act(async () => {});
  expect(harness.discovery.starts).toBe(1);
  const firstToken = harness.discovery.token;
  const stale = harness.discovery.listeners[0]!;
  act(() => {
    for (const listener of [...harness.discovery.listeners]) {
      listener({
        token: firstToken,
        phase: "ready",
        names: ["AppShare on Mac Studio"],
        unnamedCount: 0,
      });
    }
  });
  expect(harness.announce).toHaveBeenCalledTimes(1);

  await act(async () => button("Close Add Mac")?.click());
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
  await act(async () => button("Finish dismissal")?.click());
  expect(container.querySelector("[data-saved-macs]")).not.toBeNull();
  const savedAfterClose = harness.savedRenders;

  // Late events cannot repaint the Saved list, announce or crash the screen.
  act(() => stale({ token: firstToken, phase: "policyDenied", names: [], unnamedCount: 0 }));
  expect(harness.savedRenders).toBe(savedAfterClose);
  expect(harness.announce).toHaveBeenCalledTimes(1);

  // Re-entry still owns exactly one browse.
  act(() => button("Add Mac")?.click());
  expect(harness.discovery.starts).toBe(2);
  expect(harness.discovery.listeners).toHaveLength(1);
  const secondToken = harness.discovery.token;
  act(() => root.unmount());
  expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(secondToken);
});

networkTest(
  "suspends at will-disappear and resumes one browse after a cancelled swipe",
  async () => {
    harness.local = true;
    harness.reader = true;
    harness.nativeLifecycle = true;
    harness.anchorTag = 42;
    const closed = vi.fn();
    const sheet = setup(closed);
    await act(async () => {});
    act(() => {
      for (const listener of [...harness.discovery.listeners]) {
        listener({
          token: harness.discovery.token,
          phase: "ready",
          names: ["AppShare on Mac Studio"],
          unnamedCount: 0,
        });
      }
    });
    expect(harness.announce).toHaveBeenCalledTimes(1);
    const firstToken = harness.discovery.token;
    const stale = harness.discovery.listeners[0]!;

    // The swipe starts disappearing: suspend without forcing the close.
    await sheet.press("Will disappear");
    expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
    expect(harness.discovery.listeners).toHaveLength(0);
    expect(closed).not.toHaveBeenCalled();
    expect(sheet.container.querySelector('[data-open="true"]')).not.toBeNull();

    // A callback while suspended cannot repaint or announce.
    act(() => {
      stale({ token: firstToken, phase: "policyDenied", names: [], unnamedCount: 0 });
    });
    expect(sheet.text()).not.toContain("Local Network access is blocked");
    expect(harness.announce).toHaveBeenCalledTimes(1);

    // The swipe is cancelled: exactly one observer resumes.
    await sheet.press("Did appear");
    expect(harness.discovery.starts).toBe(2);
    expect(harness.discovery.listeners).toHaveLength(1);
    // A repeated appearance does not open a second one.
    await sheet.press("Did appear");
    expect(harness.discovery.starts).toBe(2);
    expect(harness.discovery.listeners).toHaveLength(1);
    sheet[Symbol.dispose]();
  },
);

networkTest("keeps a final dismissal suspended and never repaints after it", async () => {
  harness.local = true;
  harness.reader = true;
  harness.nativeLifecycle = true;
  harness.interactiveDismiss = true;
  harness.anchorTag = 42;
  const closed = vi.fn();
  const sheet = setup(closed);
  await act(async () => {});
  act(() => {
    for (const listener of [...harness.discovery.listeners]) {
      listener({
        token: harness.discovery.token,
        phase: "ready",
        names: ["AppShare on Mac Studio"],
        unnamedCount: 0,
      });
    }
  });
  expect(harness.announce).toHaveBeenCalledTimes(1);
  const token = harness.discovery.token;
  const stale = harness.discovery.listeners[0]!;

  await sheet.press("Will disappear");
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(token);
  await sheet.press("Did disappear");
  // didDismiss is final: even a late appearance cannot restart the browse.
  await sheet.press("Did appear");
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.listeners).toHaveLength(0);
  await sheet.press("Dismiss natively");
  expect(closed).toHaveBeenCalledOnce();

  // No callback after the final dismissal may repaint or announce.
  act(() => {
    stale({ token, phase: "ready", names: ["AppShare on Ghost"], unnamedCount: 0 });
  });
  expect(sheet.text()).not.toContain("Ghost");
  expect(harness.announce).toHaveBeenCalledTimes(1);
  expect(harness.discovery.stop).toHaveBeenCalledTimes(1);
  sheet[Symbol.dispose]();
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
        copy: expect.objectContaining({ screenTitle: "Pair a Mac" }),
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
