import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";
import { HomeDiscoverySection } from "./HomeDiscoverySection";
import { deviceFavoriteKey } from "./savedMacs";

const harness = vi.hoisted(() => ({
  rows: [] as Array<{
    macId: string;
    name: string;
    source: "wifi" | "network" | "legacy";
    state: "saved" | "re-pair-required";
    revision: string;
  }>,
  navigation: { isFocused: () => true, addListener: () => () => {}, navigate: vi.fn() },
  discovery: {
    listeners: [] as Array<(event: Record<string, unknown>) => void>,
    token: "",
    starts: 0,
    stop: vi.fn(),
  },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: (name: string) =>
    name === "AppShareNetwork"
      ? {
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
        }
      : null,
  requireNativeView: () => null,
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => harness.navigation,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  class Value {
    setValue() {}
    stopAnimation() {}
  }
  return {
    AppState: { currentState: "active", addEventListener: () => ({ remove: () => {} }) },
    AccessibilityInfo: {
      addEventListener: () => ({ remove: () => {} }),
      isReduceMotionEnabled: async () => false,
      isScreenReaderEnabled: async () => false,
      announceForAccessibility: vi.fn(),
    },
    Animated: {
      Value,
      View: (props: { readonly children?: React.ReactNode }) =>
        React.createElement("div", null, props.children),
      spring: () => ({ start: () => {} }),
    },
    Pressable: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("react-native-gesture-handler", () => {
  const pan: Record<string, () => unknown> = {};
  for (const method of [
    "enabled",
    "activeOffsetX",
    "failOffsetY",
    "runOnJS",
    "onBegin",
    "onStart",
    "onUpdate",
    "onFinalize",
  ]) {
    pan[method] = () => pan;
  }
  return {
    Gesture: { Pan: () => pan },
    GestureDetector: (props: { readonly children?: React.ReactNode }) => props.children,
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("span", null, props.children),
  };
});
vi.mock("../../components/ui/Dialog", () => ({ confirm: vi.fn() }));
vi.mock("../../components/ui/Button", async () => {
  const React = await import("react");
  return {
    Button: (props: { readonly label: string; readonly onPress: () => void }) =>
      React.createElement("button", { onClick: props.onPress }, props.label),
  };
});
vi.mock("../../connection/homePairing", () => ({
  home: { forgetHomeMac: vi.fn() },
}));
vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  isHomeMirrorAvailable: async () => true,
}));
vi.mock("./savedMacsNative", () => ({
  readSavedMacs: async () =>
    harness.rows.length === 0
      ? { status: "ready", rows: [] }
      : { status: "ready", rows: harness.rows },
}));
vi.mock("./terminalSelection", () => ({ launchTerminal: vi.fn() }));
vi.mock("./DeviceArtwork", () => ({ DeviceArtwork: () => null }));
vi.mock("../settings/appearance/AppearancePreferencesProvider", () => ({
  useAppearancePreferences: () => ({ themeAppearance: "dark" }),
}));

const studio = {
  macId: "0123456789ABCDEF",
  name: "Mac Studio",
  source: "wifi",
  state: "saved",
  revision: "r1",
} as const;
const mini = {
  macId: "ABCDEFGHJKMNPQRS",
  name: "Mac mini",
  source: "wifi",
  state: "saved",
  revision: "r2",
} as const;

async function setup(
  props: {
    readonly query?: string;
    readonly tab?: "favorites" | "devices" | "windows";
    readonly favorites?: ReadonlySet<string>;
  } = {},
) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<SavedMacMirrorSection emptyAction={<button>Add Mac</button>} {...props} />);
  });
  return {
    container,
    text: () => container.textContent ?? "",
    button: (label: string) =>
      [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      ) ?? null,
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.rows = [];
  harness.discovery.listeners.length = 0;
  harness.discovery.token = "";
  harness.discovery.starts = 0;
  harness.discovery.stop.mockReset();
});

it("shows the empty state and the Add Mac action when nothing is saved", async () => {
  using section = await setup();
  expect(section.text()).toContain("Saved Macs");
  expect(section.text()).toContain("No Macs saved on this device.");
  expect(section.button("Add Mac")).not.toBeNull();

  using searching = await setup({ query: "Studio" });
  expect(searching.button("Add Mac")).toBeNull();
});

it("keeps a saved Mac visible by its own name and keeps search and favorites unchanged", async () => {
  harness.rows = [studio, mini];
  using section = await setup();
  expect(section.text()).toContain("Mac Studio");
  expect(section.text()).toContain("Mac mini");

  harness.rows = [studio, mini];
  using searched = await setup({ query: "studio" });
  expect(searched.text()).toContain("Mac Studio");
  expect(searched.text()).not.toContain("Mac mini");

  harness.rows = [studio, mini];
  using missing = await setup({ query: "MacBook" });
  expect(missing.text()).not.toContain("Mac Studio");
  expect(missing.text()).toContain("No saved Macs match");

  harness.rows = [studio, mini];
  using favorites = await setup({
    tab: "favorites",
    favorites: new Set([deviceFavoriteKey(studio)]),
  });
  expect(favorites.text()).toContain("Mac Studio");
  expect(favorites.text()).not.toContain("Mac mini");
});

// The Android transform inlines Platform.OS, so the mocked discovery bridge is
// unreachable there; the separation scenario needs live discovery on iOS.
const discoveryTest = it.runIf(process.env.T3_MOBILE_TEST_PLATFORM !== "android");

discoveryTest("keeps a same-name discovered Mac separate from the saved row", async () => {
  harness.rows = [studio];
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(
      <>
        <div data-section="saved">
          <SavedMacMirrorSection emptyAction={null} />
        </div>
        <div data-section="nearby">
          <HomeDiscoverySection />
        </div>
      </>,
    );
  });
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

  const saved = container.querySelector('[data-section="saved"]')!;
  const nearby = container.querySelector('[data-section="nearby"]')!;
  // Both are called Mac Studio, but neither section absorbs the other's identity.
  expect(saved.textContent).toContain("Mac Studio");
  expect(saved.textContent).toContain("Saved on this device");
  expect(nearby.textContent).toContain("Mac Studio");
  expect(nearby.textContent).toContain("Nearby names are unverified");
  expect(saved.textContent).not.toContain("unverified");
  expect(nearby.textContent).not.toContain("Saved on this device");
  // The discovered name adds no pressable identity of its own.
  expect(nearby.querySelector("button")).toBeNull();
  // The saved list still has exactly one row.
  expect(saved.textContent?.match(/Saved on this device/g)).toHaveLength(1);

  act(() => root.unmount());
});
