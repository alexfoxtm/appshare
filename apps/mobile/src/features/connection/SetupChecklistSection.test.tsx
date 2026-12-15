import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { SetupChecklistSection } from "./SetupChecklistSection";
import type { SetupChecklistFactsProps } from "./SetupChecklistSection";

const expo = vi.hoisted(() => ({ requireOptionalNativeModule: vi.fn() }));
// Platform-specific copy follows the same static rule as the other mobile
// suites: T3_MOBILE_TEST_PLATFORM=android runs the Android copy.
const harness = vi.hoisted(() => ({
  platform: (process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios") as
    | "ios"
    | "android",
}));
vi.mock("expo", () => expo);

vi.mock("react-native", async () => {
  const React = await import("react");
  type Props = {
    readonly children?: React.ReactNode;
    readonly accessible?: boolean;
    readonly accessibilityLabel?: string;
    readonly accessibilityRole?: string;
    readonly accessibilityValue?: { text?: string };
    readonly onPress?: () => void;
  };
  return {
    Platform: { OS: harness.platform },
    View: (props: Props) =>
      React.createElement(
        "div",
        {
          "aria-label": props.accessibilityLabel,
          role: props.accessibilityRole,
          "aria-valuetext": props.accessibilityValue?.text,
          // React Native's `accessible` turns the View into one accessibility
          // element and hides its descendants from the tree. Keep that fact in
          // the DOM instead of dropping it, so a test can assert what a screen
          // reader can actually reach rather than keying off aria-valuetext.
          "data-rn-accessible": props.accessible ? "true" : undefined,
        },
        props.children,
      ),
    Pressable: (props: Props) =>
      React.createElement(
        "button",
        { "aria-label": props.accessibilityLabel, onClick: props.onPress },
        props.children,
      ),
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

const unknown: SetupChecklistFactsProps = {
  discovery: null,
  localAccess: "unknown",
  pairingAvailable: true,
  savedState: "ready",
  savedMacCount: 0,
  hasNetworkMac: false,
};

// The facts the Devices tab actually hands the checklist in
// SavedMacMirrorSection: discovery stays null there (browsing from the empty
// state could prompt for Local Network access), savedMacCount/hasNetworkMac
// are derived from an empty list, and a denied permission is what makes the
// recovery checklist show at all.
const devicesDiscoveryNull: SetupChecklistFactsProps = {
  discovery: null,
  localAccess: "denied",
  pairingAvailable: true,
  savedState: "ready",
  savedMacCount: 0,
  hasNetworkMac: false,
};

/** The nearest RN accessibility element that would swallow `node`, if any. */
function accessibleAncestor(node: Element | null | undefined): Element | null {
  return node?.closest("[data-rn-accessible='true']") ?? null;
}

function setup(
  overrides: Partial<SetupChecklistFactsProps> & { onOpenNetworkSettings?: () => void } = {},
) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  const facts: SetupChecklistFactsProps = {
    discovery: overrides.discovery ?? unknown.discovery,
    localAccess: overrides.localAccess ?? unknown.localAccess,
    pairingAvailable: overrides.pairingAvailable ?? unknown.pairingAvailable,
    savedState: overrides.savedState ?? unknown.savedState,
    savedMacCount: overrides.savedMacCount ?? unknown.savedMacCount,
    hasNetworkMac: overrides.hasNetworkMac ?? unknown.hasNetworkMac,
  };
  act(() =>
    root.render(
      <SetupChecklistSection {...facts} onOpenNetworkSettings={overrides.onOpenNetworkSettings} />,
    ),
  );
  const rows = () =>
    [...container.querySelectorAll("[aria-valuetext]")].map(
      (row) => row.getAttribute("aria-label") ?? "",
    );
  const buttons = () =>
    [...container.querySelectorAll("button")].map(
      (button) => button.getAttribute("aria-label") ?? "",
    );
  return {
    container,
    rows,
    text: () => container.textContent ?? "",
    buttons,
    // What a screen reader can reach: a Pressable inside an accessible View
    // is not independently focusable on a device.
    reachableButtons: () =>
      [...container.querySelectorAll("button")]
        .filter((button) => accessibleAncestor(button) === null)
        .map((button) => button.getAttribute("aria-label") ?? ""),
    press: (label: string) => {
      const button = [...container.querySelectorAll("button")].find(
        (candidate) => candidate.getAttribute("aria-label") === label,
      );
      expect(button).not.toBeUndefined();
      act(() => {
        button?.dispatchEvent(new MouseEvent("click", { bubbles: true }));
      });
    },
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  expo.requireOptionalNativeModule.mockClear();
});

it("shows four labeled steps with text states, never color-only", () => {
  using section = setup();
  expect(section.text()).toContain("Setup checklist");
  expect(section.rows()).toHaveLength(4);
  // Every row announces its state in words.
  for (const row of section.rows()) {
    expect(row).toMatch(/^(Done|Waiting|Needs action)\./);
  }
  expect(section.rows().filter((row) => row.startsWith("Waiting."))).toHaveLength(4);
});

it("gives every unfinished step a short action", () => {
  using section = setup();
  expect(section.text()).toContain("On your Mac, open AppShare → Pair Device…");
  expect(section.text()).toContain("Join the same Wi-Fi as your Mac");
  expect(section.text()).toContain(
    harness.platform === "android"
      ? "Allow Nearby devices access when asked."
      : "Allow Local Network access when asked.",
  );
  expect(section.text()).toContain("Choose Add Mac to pair over Wi-Fi.");
});

it("hides itself when everything is ready", () => {
  using section = setup({
    discovery: { phase: "ready", names: ["AppShare on Mac Studio"], unnamedCount: 0 },
    localAccess: "granted",
    savedMacCount: 1,
  });
  expect(section.text()).toBe("");
  expect(section.rows()).toHaveLength(0);
});

it("marks blocked steps and offers the existing network settings link only", () => {
  const onOpenNetworkSettings = vi.fn();
  using section = setup({
    discovery: { phase: "unavailable", names: [], unnamedCount: 0 },
    localAccess: "denied",
    onOpenNetworkSettings,
  });
  const rows = section.rows();
  expect(rows.filter((row) => row.startsWith("Needs action."))).toHaveLength(3);
  // A denied Nearby-devices state names Nearby devices, not Local Network.
  expect(section.text()).toContain("Allow Nearby devices for AppShare in Settings.");
  expect(section.text()).not.toContain("Local Network");
  // The network step links to the existing settings page; nothing else links anywhere.
  expect(section.buttons()).toEqual(["AppShare Network"]);
  section.press("AppShare Network");
  expect(onOpenNetworkSettings).toHaveBeenCalledTimes(1);
});

it("names an iOS policy denial as the Local Network permission", () => {
  using section = setup({
    discovery: { phase: "policyDenied", names: [], unnamedCount: 0 },
  });
  expect(section.text()).toContain("Turn on Local Network for AppShare in Settings.");
  expect(section.text()).not.toContain("Nearby devices");
});

it("names the pending permission for the current platform", () => {
  using section = setup();
  expect(section.text()).toContain(
    harness.platform === "android"
      ? "Allow Nearby devices access when asked."
      : "Allow Local Network access when asked.",
  );
});

it("shows no settings link when the parent provides no affordance", () => {
  using section = setup({
    discovery: { phase: "unavailable", names: [], unnamedCount: 0 },
  });
  expect(section.buttons()).toEqual([]);
  expect(section.text()).toContain("Connect AppShare Network in Settings.");
});

it("keeps discovery-dependent steps waiting on the Devices discovery=null fixture", () => {
  // Devices never browses, so discovery is null: nothing may claim a step is
  // done or blocked from a search that never ran. With an unknown permission
  // there is no blocked step, so no recovery action is offered either.
  using section = setup({ ...devicesDiscoveryNull, localAccess: "unknown" });
  expect(section.rows()).toHaveLength(4);
  expect(section.rows().every((row) => row.startsWith("Waiting."))).toBe(true);
  expect(section.buttons()).toEqual([]);
});

it("keeps the recovery button outside every accessible ancestor", () => {
  const onOpenNetworkSettings = vi.fn();
  using section = setup({ ...devicesDiscoveryNull, onOpenNetworkSettings });
  // The denied permission is the blocked step that earns the checklist here.
  expect(section.rows().filter((row) => row.startsWith("Needs action."))).toHaveLength(1);
  const button = [...section.container.querySelectorAll("button")].find(
    (candidate) => candidate.getAttribute("aria-label") === "AppShare Network",
  );
  expect(button).not.toBeUndefined();
  // Independently focusable: a real button element, not hidden inside text.
  expect(button?.tagName).toBe("BUTTON");
  // No accessible View groups it, so VoiceOver/TalkBack can activate it
  // independently of the status/explanation text.
  expect(accessibleAncestor(button)).toBeNull();
  expect(section.reachableButtons()).toEqual(["AppShare Network"]);
  section.press("AppShare Network");
  expect(onOpenNetworkSettings).toHaveBeenCalledTimes(1);
});

it("requests nothing by itself: no native modules, no navigation, no polling", () => {
  vi.useFakeTimers();
  try {
    const onOpenNetworkSettings = vi.fn();
    using section = setup({ onOpenNetworkSettings });
    expect(expo.requireOptionalNativeModule).not.toHaveBeenCalled();
    expect(onOpenNetworkSettings).not.toHaveBeenCalled();
    expect(vi.getTimerCount()).toBe(0);
  } finally {
    vi.useRealTimers();
  }
  expect(expo.requireOptionalNativeModule).not.toHaveBeenCalled();
});
