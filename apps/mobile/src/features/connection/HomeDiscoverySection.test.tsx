import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { HomeDiscoverySection } from "./HomeDiscoverySection";

const harness = vi.hoisted(() => ({
  platform: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  discovery: {
    listeners: [] as Array<(event: Record<string, unknown>) => void>,
    token: "",
    starts: 0,
    stop: vi.fn(),
  },
  navigation: {
    focused: true,
    focus: [] as Array<() => void>,
    blur: [] as Array<() => void>,
  },
  appState: {
    current: "active",
    listeners: [] as Array<(state: string) => void>,
  },
  reader: false,
  readerListeners: [] as Array<(enabled: boolean) => void>,
  announce: vi.fn(),
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => ({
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
}));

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
  };
  return { useNavigation: () => navigation };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Platform: { OS: harness.platform },
    AppState: {
      get currentState() {
        return harness.appState.current;
      },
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
      announceForAccessibility: harness.announce,
    },
    Pressable: (props: {
      readonly children?: React.ReactNode;
      readonly disabled?: boolean;
      readonly onPress?: () => void;
    }) =>
      React.createElement(
        "button",
        { disabled: props.disabled, onClick: props.onPress },
        props.children,
      ),
    ActivityIndicator: () => null,
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

function setup(onPolicyDenied = vi.fn()) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<HomeDiscoverySection onPolicyDenied={onPolicyDenied} />));
  return {
    container,
    onPolicyDenied,
    emit: (snapshot: {
      readonly phase: string;
      readonly names?: readonly string[];
      readonly unnamedCount?: number;
    }) =>
      act(() => {
        for (const listener of Array.from(harness.discovery.listeners)) {
          listener({
            token: harness.discovery.token,
            names: [],
            unnamedCount: 0,
            ...snapshot,
          });
        }
      }),
    text: () => container.textContent ?? "",
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.discovery.listeners.length = 0;
  harness.discovery.token = "";
  harness.discovery.starts = 0;
  harness.discovery.stop.mockReset();
  harness.navigation.focused = true;
  harness.navigation.focus.length = 0;
  harness.navigation.blur.length = 0;
  harness.appState.current = "active";
  harness.appState.listeners.length = 0;
  harness.reader = false;
  harness.readerListeners.length = 0;
  harness.announce.mockReset();
});

// The react project folds Platform.OS in homeDiscovery.ts, so the native
// discovery bridge only exists under the iOS transform. Android reports it unavailable.
const networkTest = it.runIf(harness.platform === "ios");

networkTest("shows each discovery state in plain language", () => {
  using section = setup();
  expect(section.text()).toContain("Looking for Macs on your local network");

  section.emit({ phase: "ready", names: ["AppShare on Mac Studio"] });
  expect(section.text()).toContain("Mac Studio");
  expect(section.text()).toContain("Nearby names are unverified");
  expect(section.onPolicyDenied).toHaveBeenLastCalledWith(false);

  section.emit({ phase: "policyDenied" });
  expect(section.text()).toContain("Local Network access is blocked");
  expect(section.onPolicyDenied).toHaveBeenLastCalledWith(true);

  section.emit({ phase: "unavailable" });
  expect(section.text()).toContain("Nearby discovery is unavailable on this device");

  section.emit({ phase: "failed" });
  expect(section.text()).toContain("Couldn’t search the local network");

  section.emit({ phase: "ready" });
  expect(section.text()).toContain("No Macs found yet");
});

networkTest("offers a retry that disposes the failed search and starts it again", () => {
  using section = setup();
  expect(harness.discovery.starts).toBe(1);
  const failedToken = harness.discovery.token;

  section.emit({ phase: "failed" });
  expect(section.text()).toContain("Couldn’t search the local network");
  const retry = [...section.container.querySelectorAll("button")].find(
    (button) => button.textContent === "Try again",
  );
  expect(retry).toBeDefined();

  act(() => retry?.click());
  expect(harness.discovery.stop).toHaveBeenCalledWith(failedToken);
  expect(harness.discovery.starts).toBe(2);
  expect(section.text()).toContain("Looking for Macs on your local network");
});

networkTest("gives an empty Mac list and a failed search their own reason and a retry", () => {
  using section = setup();
  const tryAgain = () =>
    [...section.container.querySelectorAll("button")].find(
      (button) => button.textContent === "Try again",
    );
  expect(harness.discovery.starts).toBe(1);

  section.emit({ phase: "ready" });
  expect(section.text()).toContain("No Macs found yet");
  expect(tryAgain()).toBeDefined();
  act(() => tryAgain()?.click());
  expect(harness.discovery.starts).toBe(2);
  expect(section.text()).toContain("Looking for Macs on your local network");

  section.emit({ phase: "failed" });
  expect(section.text()).toContain("Couldn’t search the local network");
  expect(section.text()).not.toContain("No Macs found yet");
  expect(tryAgain()).toBeDefined();
  act(() => tryAgain()?.click());
  expect(harness.discovery.starts).toBe(3);
});

networkTest("never shows an ambiguous Bonjour label, an address or a credential", () => {
  using section = setup();
  section.emit({
    phase: "ready",
    names: [
      "AppShare on Mac Studio",
      "AppShare on MacBook Pro",
      "AppShare on 10.0.0.5",
      "AppShare on secret-token",
      "AppShare on 0123456789ABCDEF",
    ],
    unnamedCount: 1,
  });
  expect(section.text()).toContain("Mac Studio");
  expect(section.text()).toContain("MacBook Pro");
  expect(section.text()).not.toContain("10.0.0.5");
  expect(section.text()).not.toContain("secret-token");
  expect(section.text()).not.toContain("0123456789ABCDEF");
  expect(section.text()).toContain("didn’t provide a name we can show");
});

networkTest("stops native browsing on blur and background, and starts it again on focus", () => {
  using section = setup();
  expect(harness.discovery.starts).toBe(1);
  const first = harness.discovery.token;

  act(() => {
    for (const listener of Array.from(harness.navigation.blur)) listener();
  });
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(first);
  expect(section.text()).toBe("");
  expect(section.onPolicyDenied).toHaveBeenLastCalledWith(false);

  act(() => {
    for (const listener of Array.from(harness.navigation.focus)) listener();
  });
  expect(harness.discovery.starts).toBe(2);
  const second = harness.discovery.token;

  act(() => {
    for (const listener of Array.from(harness.appState.listeners)) listener("background");
  });
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(second);

  act(() => {
    for (const listener of Array.from(harness.appState.listeners)) listener("active");
  });
  expect(harness.discovery.starts).toBe(3);
});

networkTest("announces committed status changes only when a screen reader is on", async () => {
  harness.reader = true;
  using section = setup();
  await act(async () => {});
  expect(harness.announce).not.toHaveBeenCalled();

  section.emit({ phase: "ready", names: ["AppShare on Mac Studio"] });
  expect(harness.announce).toHaveBeenCalledTimes(1);
  expect(harness.announce).toHaveBeenCalledWith(
    expect.stringContaining("Nearby names are unverified"),
  );

  // The same status is not replayed.
  section.emit({ phase: "ready", names: ["AppShare on Mac Studio"] });
  expect(harness.announce).toHaveBeenCalledTimes(1);
});

it.runIf(harness.platform === "android")(
  "reports nearby discovery unavailable without starting native browsing",
  () => {
    using section = setup();
    expect(section.text()).toContain("Nearby discovery is unavailable on this device");
    expect(harness.discovery.starts).toBe(0);
    expect(harness.discovery.stop).not.toHaveBeenCalled();
  },
);
