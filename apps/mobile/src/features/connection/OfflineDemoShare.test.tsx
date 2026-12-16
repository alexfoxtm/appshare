import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { OfflineDemoShare } from "./OfflineDemoShare";

const harness = vi.hoisted(() => ({
  navigate: vi.fn(),
  prepareHomeRoute: vi.fn(),
  connectRoute: vi.fn(),
  connect: vi.fn(),
}));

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
  getAppShareMirror: () => ({
    prepareHomeRoute: harness.prepareHomeRoute,
    connectRoute: harness.connectRoute,
    connect: harness.connect,
  }),
  isHomeMirrorAvailable: async () => true,
}));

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
  harness.prepareHomeRoute.mockClear();
  harness.connectRoute.mockClear();
  harness.connect.mockClear();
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

it("sends no input anywhere: no navigation, no mirror route, no text fields", () => {
  using demo = setup();
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");
  demo.press("Close demo");
  demo.press("Try an offline demo. Local test pattern, no Mac needed.");

  expect(harness.navigate).not.toHaveBeenCalled();
  expect(harness.prepareHomeRoute).not.toHaveBeenCalled();
  expect(harness.connectRoute).not.toHaveBeenCalled();
  expect(harness.connect).not.toHaveBeenCalled();
  expect(demo.container.querySelectorAll("input, textarea").length).toBe(0);
});
