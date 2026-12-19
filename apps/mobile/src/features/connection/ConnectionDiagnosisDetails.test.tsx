/**
 * The Connection diagnosis details' copy feedback and screen reader labels:
 * a successful copy says Copied for two seconds and announces it, a repeat
 * press restarts that window, every hop speaks its result instead of its glyph
 * or raw code, repeated steps keep both rows, and a failed copy keeps its
 * message and still hands over the diagnostics.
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
  holdCopy: false,
  releaseCopy: null as (() => void) | null,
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
    if (harness.holdCopy) {
      await new Promise<void>((resolve) => {
        harness.releaseCopy = resolve;
      });
    }
    return harness.copySucceeds;
  },
  copyTextWithHaptic: (value: string) => {
    harness.fallbackCopies.push(value);
  },
}));

vi.mock("../observability/appReportExport", () => ({
  createAppObservabilityReportExport: (options: { write: (text: string) => Promise<void> }) => {
    let exporting = false;
    return {
      exportReport: async () => {
        if (exporting) return { report: null, failure: null, exporting: true };
        exporting = true;
        try {
          await options.write("Observability report");
          return { report: null, failure: null, exporting: false };
        } catch (error) {
          return {
            report: null,
            failure: error instanceof Error ? error.message : String(error),
            exporting: false,
          };
        } finally {
          exporting = false;
        }
      },
    };
  },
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
    hopLabels: () =>
      [...container.querySelectorAll("span[aria-label]")].map(
        (element) => element.getAttribute("aria-label") ?? "",
      ),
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
  harness.holdCopy = false;
  harness.releaseCopy = null;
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

    act(() => vi.advanceTimersByTime(1_999));
    expect(details.button().textContent).toBe("Copied");

    act(() => vi.advanceTimersByTime(1));
    expect(details.button().textContent).toBe("Copy diagnostics");
  } finally {
    vi.useRealTimers();
  }
});

const RAW_HOP_CODES = ["ok", "failed", "unchecked", "device", "relay", "tunnel", "server"] as const;

const hopCases: ReadonlyArray<{
  readonly name: string;
  readonly hops: ConnectionDiagnosis["hops"];
  readonly expectedLabels: readonly string[];
}> = [
  {
    name: "an ok hop",
    hops: [{ hop: "device", label: "This iPad", result: "ok" }],
    expectedLabels: ["This iPad · Passed"],
  },
  {
    name: "a failed hop",
    hops: [{ hop: "relay", label: "Relay", result: "failed" }],
    expectedLabels: ["Relay · Failed"],
  },
  {
    name: "an unchecked hop",
    hops: [{ hop: "tunnel", label: "Tunnel", result: "unchecked" }],
    expectedLabels: ["Tunnel · Not checked"],
  },
  {
    name: "an empty hop list",
    hops: [],
    expectedLabels: [],
  },
];

it.each(hopCases)("speaks $name without glyphs or raw codes", ({ hops, expectedLabels }) => {
  using details = setup({ ...diagnosis, hops });
  const labels = details.hopLabels();
  expect(labels).toEqual(expectedLabels);
  for (const label of labels) {
    expect(label).not.toMatch(/[✓✕–]/);
    for (const code of RAW_HOP_CODES) {
      expect(label, code).not.toContain(code);
    }
  }
});

it("restarts the Copied window when copy is pressed again", async () => {
  vi.useFakeTimers();
  try {
    using details = setup();
    act(() => details.button().click());
    await act(async () => {});
    expect(details.button().textContent).toBe("Copied");

    act(() => vi.advanceTimersByTime(1_500));
    expect(details.button().textContent).toBe("Copied");

    act(() => details.button().click());
    await act(async () => {});

    act(() => vi.advanceTimersByTime(1_000));
    expect(details.button().textContent).toBe("Copied");

    act(() => vi.advanceTimersByTime(1_000));
    expect(details.button().textContent).toBe("Copy diagnostics");
    expect(harness.announce).toHaveBeenCalledTimes(2);
  } finally {
    vi.useRealTimers();
  }
});

it("does not confirm Copied for a press that joins an export still in flight", async () => {
  vi.useFakeTimers();
  try {
    harness.holdCopy = true;
    using details = setup();

    act(() => details.button().click());
    act(() => details.button().click());
    await act(async () => {});

    expect(harness.copies).toHaveLength(1);
    expect(details.button().textContent).toBe("Copy diagnostics");
    expect(harness.announce).not.toHaveBeenCalled();

    await act(async () => {
      harness.releaseCopy?.();
    });
    await act(async () => {});

    expect(details.button().textContent).toBe("Copied");
    expect(harness.announce).toHaveBeenCalledTimes(1);
  } finally {
    harness.holdCopy = false;
    harness.releaseCopy = null;
    vi.useRealTimers();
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
