import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";

const harness = vi.hoisted(() => ({
  rows: [] as Array<{
    macId: string;
    name: string;
    source: "wifi" | "network" | "legacy";
    state: "saved" | "re-pair-required";
    revision: string;
  }>,
  navigation: { isFocused: () => true, addListener: () => () => {}, navigate: vi.fn() },
}));

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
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
    },
    Animated: {
      Value,
      View: (props: { readonly children?: React.ReactNode }) =>
        React.createElement("div", null, props.children),
      spring: () => ({ start: () => {} }),
    },
    Pressable: (props: {
      readonly children?: React.ReactNode;
      readonly onPress?: () => void;
      readonly accessibilityLabel?: string;
    }) =>
      React.createElement(
        "div",
        { "aria-label": props.accessibilityLabel, onClick: props.onPress },
        props.children,
      ),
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
vi.mock("../../connection/homePairing", () => ({
  home: { forgetHomeMac: vi.fn(), isHomePairingAvailable: () => true },
  readLocalNetworkAccess: () => "unknown",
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
vi.mock("./SetupChecklistSection", () => ({ SetupChecklistSection: () => null }));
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
const twin = {
  macId: "TV0123456789ABCD",
  name: "Mac Studio",
  source: "wifi",
  state: "saved",
  revision: "r3",
} as const;

async function setup(props: { readonly seenMacIds?: ReadonlySet<string> } = {}) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<SavedMacMirrorSection {...props} />);
  });
  return {
    container,
    text: () => container.textContent ?? "",
    count: (label: string) => (container.textContent ?? "").split(label).length - 1,
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.rows = [];
  harness.navigation.navigate.mockClear();
});

it("reads every saved Mac as not seen until an identity is reported", async () => {
  harness.rows = [studio, mini];
  using section = await setup();
  expect(section.text()).toContain("Mac Studio");
  expect(section.text()).toContain("Mac mini");
  expect(section.count("Not seen")).toBe(2);
  expect(section.count("Reachable")).toBe(0);
});

it("marks only the exact seen identity reachable, never a same-named twin", async () => {
  harness.rows = [studio, twin];
  using section = await setup({ seenMacIds: new Set([studio.macId]) });
  // Duplicate display names are disambiguated in macId order, so the first
  // row is the seen studio and the second is the unseen twin. A reversed
  // assignment would fail here; counts alone would not catch it.
  const rows = [
    ...section.container.querySelectorAll('[aria-label^="Start screen mirror · Mac Studio"]'),
  ].map((row) => row.getAttribute("aria-label") ?? "");
  expect(rows).toHaveLength(2);
  const seenRow = rows.find((row) => row.includes("Mac Studio · 1"));
  const twinRow = rows.find((row) => row.includes("Mac Studio · 2"));
  if (seenRow === undefined || twinRow === undefined) {
    throw new Error(`expected two disambiguated rows, saw: ${JSON.stringify(rows)}`);
  }
  expect(seenRow).toContain("Reachable");
  expect(seenRow).not.toContain("Not seen");
  expect(twinRow).toContain("Not seen");
  expect(twinRow).not.toContain("Reachable");
});

it("shows the offline demo share entry while no Mac is reachable", async () => {
  harness.rows = [studio, mini];
  using none = await setup();
  expect(none.text()).toContain("Try an offline demo");

  harness.rows = [studio, mini];
  using some = await setup({ seenMacIds: new Set([mini.macId]) });
  expect(some.text()).toContain("Reachable");
  expect(some.text()).not.toContain("Try an offline demo");
});

it("offers the offline demo on the empty Devices list too", async () => {
  using section = await setup();
  expect(section.text()).toContain("No Macs saved on this device.");
  expect(section.text()).toContain("Try an offline demo");
});
