import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { OfflineDemoShare } from "./OfflineDemoShare";

const harness = vi.hoisted(() => {
  // The actual input path: every native method that can move the Mac, ask
  // for control, or open a route. The demo must never touch any of them.
  const inputMethods = [
    "requestRouteControl",
    "stopRouteControl",
    "setRouteKeyboard",
    "sendRouteKey",
    "setRouteInputMode",
  ];
  // Everything else that could open or steer a session, for completeness.
  const sessionMethods = [
    "startDiscovery",
    "stopDiscovery",
    "getMacs",
    "connect",
    "disconnect",
    "prepareRoute",
    "prepareHomeRoute",
    "connectRoute",
    "releaseRoute",
    "beginRouteFocus",
    "endRouteFocus",
    "shareRoute",
    "stopSharingRoute",
    "disconnectRoute",
    "getConnectionState",
    "getSources",
    "shareScreen",
    "requestWindowChoices",
    "shareWindowChoice",
    "shareWindowId",
    "stopSharing",
    "getShareState",
    "getHostSettings",
    "changeQuality",
    "changeQualityField",
  ];
  const spies: Record<string, ReturnType<typeof vi.fn>> = {};
  for (const name of [...inputMethods, ...sessionMethods]) {
    spies[name] = vi.fn(async () => {
      throw new Error("notConnected");
    });
  }
  spies.addListener = vi.fn(() => ({ remove: () => {} }));
  return {
    navigate: vi.fn(),
    textInput: vi.fn((..._args: unknown[]) => null),
    inputMethods,
    sessionMethods,
    spies,
  };
});

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    Pressable: (props: {
      readonly children?: React.ReactNode;
      readonly onPress?: () => void;
      readonly accessibilityLabel?: string;
    }) =>
      React.createElement(
        "button",
        { "aria-label": props.accessibilityLabel, onClick: props.onPress },
        props.children,
      ),
    View: (props: { readonly children?: React.ReactNode }) =>
      React.createElement("div", null, props.children),
    // The only text-entry surface React Native offers. A spy, so any future
    // input field in the demo fails this suite instead of shipping one.
    TextInput: (...args: unknown[]) => harness.textInput(...args),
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

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => ({ navigate: harness.navigate }),
}));

vi.mock("../../../modules/appshare-mirror/src/index.ts", () => ({
  getAppShareMirror: () => harness.spies,
  isHomeMirrorAvailable: async () => true,
}));

// Aliases for the assertions below; the lists live in the hoisted harness.
const INPUT_METHODS = [...harness.inputMethods];
const SESSION_METHODS = [...harness.sessionMethods];

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<OfflineDemoShare />));
  return {
    container,
    text: () => container.textContent ?? "",
    press: (label: string) =>
      act(() => {
        const button = [...container.querySelectorAll("button")].find(
          (candidate) => candidate.getAttribute("aria-label") === label,
        );
        if (!button) throw new Error(`missing button: ${label}`);
        button.dispatchEvent(new MouseEvent("click", { bubbles: true }));
      }),
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.navigate.mockClear();
  harness.textInput.mockClear();
  for (const spy of Object.values(harness.spies)) spy.mockClear();
});

it("offers the offline demo entry and opens a labelled demo panel", () => {
  using demo = setup();
  expect(demo.text()).toContain("Try an offline demo");

  demo.press("Try an offline demo. Local test pattern, no Mac needed.");
  expect(demo.text()).toContain("Offline demo");
  expect(demo.text()).toContain("Demo");
  expect(demo.text()).toContain("Nothing is shared and no input is sent.");
});

it("closes the demo back to the entry", () => {
  using demo = setup();
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");
  expect(demo.text()).toContain("Offline demo");

  demo.press("Close demo");
  expect(demo.text()).toContain("Try an offline demo");
  expect(demo.text()).not.toContain("Nothing is shared and no input is sent.");
});

it("sends no input anywhere: the native input path stays untouched", () => {
  using demo = setup();
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");
  demo.press("Close demo");
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");

  for (const name of INPUT_METHODS) {
    expect(harness.spies[name], name).not.toHaveBeenCalled();
  }
});

it("opens no session either: navigation and every route call stay untouched", () => {
  using demo = setup();
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");
  demo.press("Close demo");

  expect(harness.navigate).not.toHaveBeenCalled();
  for (const name of SESSION_METHODS) {
    expect(harness.spies[name], name).not.toHaveBeenCalled();
  }
});

it("renders no text-entry surface, structurally", () => {
  using demo = setup();
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");

  expect(harness.textInput).not.toHaveBeenCalled();
  expect(demo.container.querySelectorAll("input, textarea, select").length).toBe(0);
  expect(demo.container.querySelectorAll('[contenteditable="true"]').length).toBe(0);
});
