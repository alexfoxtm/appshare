// oxlint-disable-next-line t3code/no-dom-test-environment -- Mobile's React project uses a shared file allowlist outside this feature.
// @vitest-environment jsdom

/**
 * The Android split-inset observer: it starts empty, delivers each source's
 * four edges, keeps the last report when values are unchanged, and the
 * non-Android fallback draws no observer and reports no insets.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const native = vi.hoisted(() => ({
  props: null as null | Record<string, unknown>,
}));

vi.mock("expo", () => ({
  requireNativeView: () => (props: Record<string, unknown>) => {
    native.props = props;
    return null;
  },
}));

import type {
  AndroidWindowInsetsReport,
  NativeWindowEdgeInsets,
  NativeWindowInsets,
} from "./AndroidWindowInsets";
import { useAndroidWindowInsets as useFallbackWindowInsets } from "./AndroidWindowInsets";
import { useAndroidWindowInsets } from "./AndroidWindowInsets.android";

const edges = (
  top: number,
  right: number,
  bottom: number,
  left: number,
): NativeWindowEdgeInsets => ({ top, right, bottom, left });

const baseReport = (): NativeWindowInsets => ({
  systemBars: edges(24, 4, 16, 8),
  displayCutout: edges(30, 0, 0, 40),
  ime: edges(0, 0, 300, 0),
  imeVisible: true,
});

function bumpEdge(
  report: NativeWindowInsets,
  source: "systemBars" | "displayCutout" | "ime",
  edge: keyof NativeWindowEdgeInsets,
): NativeWindowInsets {
  const changed = { ...report[source], [edge]: report[source][edge] + 1 };
  if (source === "systemBars") return { ...report, systemBars: changed };
  if (source === "displayCutout") return { ...report, displayCutout: changed };
  return { ...report, ime: changed };
}

type ReportChange = {
  readonly name: string;
  readonly change: (report: NativeWindowInsets) => NativeWindowInsets;
};

const EDGE_CHANGES: readonly ReportChange[] = [
  ...(["systemBars", "displayCutout", "ime"] as const).flatMap((source) =>
    (["top", "right", "bottom", "left"] as const).map((edge) => ({
      name: `${source}.${edge}`,
      change: (report: NativeWindowInsets) => bumpEdge(report, source, edge),
    })),
  ),
  {
    name: "imeVisible",
    change: (report: NativeWindowInsets) => ({ ...report, imeVisible: !report.imeVisible }),
  },
];

function setup() {
  native.props = null;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  let latest: AndroidWindowInsetsReport | null = null;

  function Probe() {
    latest = useAndroidWindowInsets();
    return <>{latest.observer}</>;
  }

  return {
    report(): AndroidWindowInsetsReport {
      if (latest === null) throw new Error("hook never rendered");
      return latest;
    },
    observerProps(): Record<string, unknown> | null {
      return native.props;
    },
    async render() {
      await act(async () => root.render(<Probe />));
    },
    deliver(next: NativeWindowInsets) {
      const onInsetsChange = native.props?.onInsetsChange as
        | ((payload: { nativeEvent: NativeWindowInsets }) => void)
        | undefined;
      act(() => {
        onInsetsChange?.({ nativeEvent: next });
      });
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
      vi.unstubAllGlobals();
    },
  };
}

it("starts with no insets and mounts a non-interactive full-stage observer", async () => {
  const harness = setup();
  try {
    await harness.render();
    expect(harness.report().insets).toBeNull();
    expect(harness.report().observer).not.toBeNull();
    const props = harness.observerProps();
    expect(props?.pointerEvents).toBe("none");
    expect(props?.style).toEqual({
      position: "absolute",
      top: 0,
      right: 0,
      bottom: 0,
      left: 0,
    });
    expect(typeof props?.onInsetsChange).toBe("function");
  } finally {
    await harness.dispose();
  }
});

it("delivers a report and keeps the last object when values are unchanged", async () => {
  const harness = setup();
  try {
    await harness.render();
    const first = baseReport();
    harness.deliver(first);
    expect(harness.report().insets).toBe(first);

    const equalValues = baseReport();
    harness.deliver(equalValues);
    expect(harness.report().insets).toBe(first);

    const changed = { ...equalValues, imeVisible: false };
    harness.deliver(changed);
    expect(harness.report().insets).toBe(changed);
  } finally {
    await harness.dispose();
  }
});

it.each(EDGE_CHANGES)("a change to $name replaces the reported insets", async ({ change }) => {
  const harness = setup();
  try {
    await harness.render();
    const base = baseReport();
    harness.deliver(base);
    const next = change(base);
    harness.deliver(next);
    expect(harness.report().insets).toBe(next);
  } finally {
    await harness.dispose();
  }
});

it("off Android reports no insets and draws no observer", async () => {
  native.props = null;
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  let latest: AndroidWindowInsetsReport | null = null;

  function Probe() {
    latest = useFallbackWindowInsets();
    return null;
  }

  try {
    await act(async () => root.render(<Probe />));
    expect(latest).toEqual({ insets: null, observer: null });
    expect(native.props).toBeNull();
  } finally {
    await act(async () => root.unmount());
    container.remove();
    vi.unstubAllGlobals();
  }
});
