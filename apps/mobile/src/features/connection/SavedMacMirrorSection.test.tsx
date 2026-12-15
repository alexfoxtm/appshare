import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { SavedMacMirrorSection } from "./SavedMacMirrorSection";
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
  launchTerminal: vi.fn(),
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
      readonly accessibilityLabel?: string;
      readonly onPress?: () => void;
    }) =>
      props.accessibilityLabel
        ? React.createElement(
            "button",
            { "aria-label": props.accessibilityLabel, onClick: props.onPress },
            props.children,
          )
        : React.createElement("div", null, props.children),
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
vi.mock("./terminalSelection", () => ({ launchTerminal: harness.launchTerminal }));
vi.mock("./DeviceArtwork", () => ({ DeviceArtwork: () => null }));
vi.mock("./SetupChecklistSection", async () => {
  const React = await import("react");
  return {
    SetupChecklistSection: (props: {
      readonly savedState?: string;
      readonly onOpenNetworkSettings?: () => void;
    }) =>
      React.createElement(
        "div",
        null,
        `Setup checklist (${props.savedState ?? "unknown"})`,
        props.onOpenNetworkSettings
          ? React.createElement(
              "button",
              { onClick: props.onOpenNetworkSettings },
              "AppShare Network",
            )
          : null,
      ),
  };
});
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
    labelled: (label: string) =>
      container.querySelector<HTMLButtonElement>(`button[aria-label="${label}"]`),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.rows = [];
  harness.navigation.navigate.mockClear();
  harness.launchTerminal.mockClear();
});

it("shows the empty state and the Add Mac action when nothing is saved", async () => {
  using section = await setup();
  expect(section.text()).toContain("Saved Macs");
  expect(section.text()).toContain("No Macs saved on this device.");
  expect(section.button("Add Mac")).not.toBeNull();

  using searching = await setup({ query: "Studio" });
  expect(searching.button("Add Mac")).toBeNull();
});

it("shows the setup checklist on the empty Devices state and keeps Add Mac", async () => {
  using section = await setup();
  expect(section.text()).toContain("Setup checklist (ready)");
  expect(section.button("Add Mac")).not.toBeNull();
  expect(section.button("AppShare Network")).not.toBeNull();
});

it("links the checklist only to the existing AppShare Network settings page", async () => {
  using section = await setup();
  section.button("AppShare Network")?.click();
  expect(harness.navigation.navigate).toHaveBeenCalledWith("SettingsAppShareNetwork");
});

it("hides the checklist once a Mac is saved or while searching", async () => {
  harness.rows = [studio];
  using saved = await setup();
  expect(saved.text()).not.toContain("Setup checklist");
  expect(saved.text()).toContain("Mac Studio");

  harness.rows = [];
  using searching = await setup({ query: "Studio" });
  expect(searching.text()).not.toContain("Setup checklist");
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

it("gives every saved Mac card Mirror, Window and Terminal in any tab", async () => {
  for (const tab of ["devices", "windows"] as const) {
    harness.rows = [studio];
    using section = await setup({ tab });
    expect(section.labelled("Start screen mirror · Mac Studio")).not.toBeNull();
    expect(section.labelled("Choose a window · Mac Studio")).not.toBeNull();
    expect(section.labelled("Open Terminal · Mac Studio")).not.toBeNull();

    await act(async () => section.labelled("Choose a window · Mac Studio")!.click());
    expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
      selection: expect.objectContaining({ macId: studio.macId, intent: "window" }),
    });
  }

  harness.rows = [studio];
  using screen = await setup({ tab: "windows" });
  await act(async () => screen.labelled("Start screen mirror · Mac Studio")!.click());
  expect(harness.navigation.navigate).toHaveBeenLastCalledWith("Mirror", {
    selection: expect.objectContaining({ macId: studio.macId, intent: "screen" }),
  });

  harness.rows = [studio];
  using terminal = await setup({ tab: "windows" });
  await act(async () => terminal.labelled("Open Terminal · Mac Studio")!.click());
  expect(harness.launchTerminal).toHaveBeenCalledOnce();
});

it("shows what is wrong on a card that cannot open, with no actions", async () => {
  harness.rows = [{ ...studio, source: "network", state: "re-pair-required" }];
  using network = await setup();
  expect(network.text()).toContain("Pair again to view.");
  expect(network.text()).toContain("Manage this Mac in AppShare Network.");
  expect(network.labelled("Start screen mirror · Mac Studio")).toBeNull();
  expect(network.labelled("Open Terminal · Mac Studio")).toBeNull();

  harness.rows = [{ ...mini, source: "legacy" }];
  using legacy = await setup();
  expect(legacy.labelled("Start screen mirror · Mac mini")).not.toBeNull();
  expect(legacy.labelled("Open Terminal · Mac mini")).toBeNull();
});
