import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { HomeDiscoverySection } from "./HomeDiscoverySection";

const harness = vi.hoisted(() => ({
  platform: "ios",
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
        for (const listener of [...harness.discovery.listeners]) {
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

it("shows each discovery state in plain language", () => {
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

it("never shows an ambiguous Bonjour label, an address or a credential", () => {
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

it("stops native browsing on blur and background, and starts it again on focus", () => {
  using section = setup();
  expect(harness.discovery.starts).toBe(1);
  const first = harness.discovery.token;

  act(() => {
    for (const listener of [...harness.navigation.blur]) listener();
  });
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(first);
  expect(section.text()).toBe("");
  expect(section.onPolicyDenied).toHaveBeenLastCalledWith(false);

  act(() => {
    for (const listener of [...harness.navigation.focus]) listener();
  });
  expect(harness.discovery.starts).toBe(2);
  const second = harness.discovery.token;

  act(() => {
    for (const listener of [...harness.appState.listeners]) listener("background");
  });
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(second);

  act(() => {
    for (const listener of [...harness.appState.listeners]) listener("active");
  });
  expect(harness.discovery.starts).toBe(3);
});

// The Android transform inlines Platform.OS in homeDiscovery, so the mocked
// native bridge is unreachable there; the existing tests already fail on Android.
const iosOnly = it.runIf(process.env.T3_MOBILE_TEST_PLATFORM !== "android");

iosOnly("releases native browsing on unmount and re-enters with exactly one observation", () => {
  const first = setup();
  expect(harness.discovery.starts).toBe(1);
  expect(harness.discovery.listeners).toHaveLength(1);
  const firstToken = harness.discovery.token;

  first[Symbol.dispose]();
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
  expect(harness.discovery.listeners).toHaveLength(0);

  const second = setup();
  expect(harness.discovery.starts).toBe(2);
  // Re-entry owns exactly one listener: the closed section left none behind.
  expect(harness.discovery.listeners).toHaveLength(1);
  const secondToken = harness.discovery.token;
  second[Symbol.dispose]();
  expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(secondToken);
});

iosOnly("keeps one observation across batched blur and focus and repeated events", () => {
  using section = setup();
  expect(harness.discovery.starts).toBe(1);
  const firstToken = harness.discovery.token;

  // The event boundary can deliver blur and focus in one batch.
  act(() => {
    for (const listener of [...harness.navigation.blur]) listener();
    for (const listener of [...harness.navigation.focus]) listener();
  });
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(firstToken);
  expect(harness.discovery.starts).toBe(2);
  expect(harness.discovery.listeners).toHaveLength(1);
  const secondToken = harness.discovery.token;

  // Focus while already observing must not open a second observation.
  act(() => {
    for (const listener of [...harness.navigation.focus]) listener();
  });
  expect(harness.discovery.starts).toBe(2);
  expect(harness.discovery.listeners).toHaveLength(1);

  // A repeated blur releases the same observation once.
  act(() => {
    for (const listener of [...harness.navigation.blur]) listener();
    for (const listener of [...harness.navigation.blur]) listener();
  });
  expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(secondToken);
  expect(section.text()).toBe("");
});

iosOnly("releases a denied or unavailable observation when the section goes away", () => {
  const denied = setup();
  denied.emit({ phase: "policyDenied" });
  expect(denied.text()).toContain("Local Network access is blocked");
  expect(denied.onPolicyDenied).toHaveBeenLastCalledWith(true);
  const deniedToken = harness.discovery.token;
  // A focus while the denial is displayed must not open a second observation.
  act(() => {
    for (const listener of [...harness.navigation.focus]) listener();
  });
  expect(harness.discovery.starts).toBe(1);

  act(() => {
    for (const listener of [...harness.navigation.blur]) listener();
  });
  expect(harness.discovery.stop).toHaveBeenCalledExactlyOnceWith(deniedToken);
  expect(denied.onPolicyDenied).toHaveBeenLastCalledWith(false);
  expect(denied.text()).toBe("");
  denied[Symbol.dispose]();

  const unavailable = setup();
  unavailable.emit({ phase: "unavailable" });
  expect(unavailable.text()).toContain("Nearby discovery is unavailable on this device");
  const unavailableToken = harness.discovery.token;
  unavailable[Symbol.dispose]();
  expect(harness.discovery.stop).toHaveBeenCalledTimes(2);
  expect(harness.discovery.stop).toHaveBeenLastCalledWith(unavailableToken);
});

it("announces committed status changes only when a screen reader is on", async () => {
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
