/**
 * The Connection diagnosis details' copy feedback and screen reader labels:
 * a successful copy says Copied for two seconds and announces it, every hop
 * speaks its result instead of its glyph, repeated steps keep both rows, and a
 * failed copy keeps its message and still hands over the diagnostics.
 */

import type { ConnectionDiagnosis } from "@t3tools/client-runtime/connection";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vite-plus/test";

import { ConnectionDiagnosisDetails } from "./ConnectionDiagnosisDetails";

const harness = vi.hoisted(() => ({
  copySucceeds: true,
  copies: [] as string[],
  fallbackCopies: [] as string[],
  announce: vi.fn(),
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  type Props = {
    readonly children?: React.ReactNode;
    readonly accessibilityLabel?: string;
    readonly label?: string;
    readonly disabled?: boolean;
    readonly onPress?: () => void;
  };
  return {
    Platform: { OS: "ios" },
    AccessibilityInfo: { announceForAccessibility: harness.announce },
    View: (props: Props) =>
      React.createElement("div", { "aria-label": props.accessibilityLabel }, props.children),
    Pressable: (props: Props) =>
      React.createElement(
        "button",
        {
          "aria-label": props.accessibilityLabel ?? props.label,
          disabled: props.disabled,
          onClick: props.onPress,
        },
        props.children,
      ),
    ActivityIndicator: () => null,
  };
});

vi.mock("../../components/ui/AppText", async () => {
  const React = await import("react");
  return {
    AppText: (props: {
      readonly children?: React.ReactNode;
      readonly accessibilityLabel?: string;
    }) => React.createElement("span", { "aria-label": props.accessibilityLabel }, props.children),
  };
});

vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));

vi.mock("expo-constants", () => ({ default: { expoConfig: {} } }));

// The hook beside the details reads the environment catalog; the details themselves do not.
vi.mock("../../connection/catalog", () => ({ environmentCatalog: {} }));

vi.mock("../../lib/copyTextWithHaptic", () => ({
  tryCopyTextWithHaptic: async (value: string) => {
    harness.copies.push(value);
    return harness.copySucceeds;
  },
  copyTextWithHaptic: (value: string) => {
    harness.fallbackCopies.push(value);
  },
}));

vi.mock("../observability/appReportExport", () => ({
  createAppObservabilityReportExport: (options: { write: (text: string) => Promise<void> }) => ({
    exportReport: async () => {
      try {
        await options.write("Observability report");
        return { report: null, failure: null, exporting: false };
      } catch (error) {
        return {
          report: null,
          failure: error instanceof Error ? error.message : String(error),
          exporting: false,
        };
      }
    },
  }),
}));

const diagnosis: ConnectionDiagnosis = {
  headline: "Mac mini's tunnel is offline",
  hops: [
    { hop: "device", label: "This iPad", result: "ok" },
    { hop: "relay", label: "Relay", result: "failed" },
    { hop: "tunnel", label: "Tunnel", result: "unchecked" },
  ],
  steps: ["Wake the Mac", "Check the network"],
  facts: [["Address", "192.168.1.20"]],
  moreInfoUrl: null,
};

function setup(details: ConnectionDiagnosis = diagnosis) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  const root = createRoot(container);
  act(() => root.render(<ConnectionDiagnosisDetails hostLabel="Mac mini" diagnosis={details} />));
  return {
    container,
    text: () => container.textContent ?? "",
    button: () => {
      const found = container.querySelector("button");
      if (!found) throw new Error("The copy button was not rendered");
      return found;
    },
    [Symbol.dispose]: () => act(() => root.unmount()),
  };
}

afterEach(() => {
  harness.copySucceeds = true;
  harness.copies.length = 0;
  harness.fallbackCopies.length = 0;
  harness.announce.mockReset();
});

it("shows Copied for two seconds after a successful copy and announces it", async () => {
  vi.useFakeTimers();
  try {
    using details = setup();
    expect(details.button().textContent).toBe("Copy diagnostics");

    act(() => details.button().click());
    await act(async () => {});

    expect(details.button().textContent).toBe("Copied");
    expect(harness.announce).toHaveBeenCalledWith("Copied");

    act(() => vi.advanceTimersByTime(2_000));
    expect(details.button().textContent).toBe("Copy diagnostics");
  } finally {
    vi.useRealTimers();
  }
});

it("names each hop's result for the screen reader instead of its glyph", () => {
  using details = setup();
  const labels = [...details.container.querySelectorAll("[aria-label]")].map(
    (element) => element.getAttribute("aria-label") ?? "",
  );
  expect(labels).toContain("This iPad · Passed");
  expect(labels).toContain("Relay · Failed");
  expect(labels).toContain("Tunnel · Not checked");
  for (const label of labels) {
    expect(label).not.toMatch(/[✓✕–]/);
  }
});

it("keeps every row of a repeated step without a duplicate key warning", () => {
  const errors = vi.spyOn(console, "error").mockImplementation(() => {});
  try {
    using details = setup({ ...diagnosis, steps: ["Wake the Mac", "Wake the Mac"] });
    expect(details.text()).toContain("1. Wake the Mac");
    expect(details.text()).toContain("2. Wake the Mac");
    expect(errors.mock.calls.flat().join(" ")).not.toContain("same key");
  } finally {
    errors.mockRestore();
  }
});

it("keeps the failure message and still copies the diagnostics when the copy fails", async () => {
  harness.copySucceeds = false;
  using details = setup();

  act(() => details.button().click());
  await act(async () => {});

  expect(details.text()).toContain("Couldn't copy the observability report.");
  expect(harness.fallbackCopies).toHaveLength(1);
  expect(harness.fallbackCopies[0]).toContain("AppShare connection to Mac mini");
  expect(details.button().textContent).toBe("Copy diagnostics");
  expect(harness.announce).not.toHaveBeenCalled();
});
