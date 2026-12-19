/**
 * The layout context follows the measured window. Before this provider the only
 * non-test call was the zero-size default, so every reader stayed compact.
 */

import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, test, vi } from "vite-plus/test";

const env = vi.hoisted(() => ({
  window: { width: 360, height: 840 },
  metrics: null as {
    width: number;
    height: number;
    horizontalSizeClass: "compact" | "regular";
    verticalBarEdge: "none" | "left" | "right";
    safeArea: { top: number; bottom: number; left: number; right: number };
    reservedRegions: ReadonlyArray<{
      kind: string;
      x: number;
      y: number;
      width: number;
      height: number;
    }>;
  } | null,
}));

vi.mock("react-native", () => ({
  useWindowDimensions: () => ({ ...env.window, scale: 1, fontScale: 1 }),
}));

vi.mock("../../native/native-layout-metrics", () => ({
  useNativeLayoutMetrics: () => env.metrics,
}));

import { AdaptiveWorkspaceProvider, useAdaptiveWorkspaceLayout } from "./AdaptiveWorkspaceLayout";

function Probe() {
  const { layout } = useAdaptiveWorkspaceLayout();
  return <output data-variant={layout.variant} data-split={String(layout.usesSplitView)} />;
}

function workspace() {
  return (
    <AdaptiveWorkspaceProvider>
      <Probe />
    </AdaptiveWorkspaceProvider>
  );
}

async function renderWindow(width: number, height: number) {
  env.window = { width, height };
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const draw = (node: ReactNode) => act(async () => root.render(node));
  await draw(workspace());
  const probe = () => container.querySelector("output")!;
  return {
    variant: () => probe().dataset.variant,
    split: () => probe().dataset.split,
    resize: async (nextWidth: number, nextHeight: number) => {
      env.window = { width: nextWidth, height: nextHeight };
      await draw(workspace());
    },
    dispose: () => act(async () => root.unmount()),
  };
}

afterEach(() => {
  env.metrics = null;
  vi.unstubAllGlobals();
});

test("the provider lays out from the measured window, not the zero default", async () => {
  const ui = await renderWindow(360, 840);
  try {
    // The cover screen: compact, exactly where the zero default used to sit.
    expect(ui.variant()).toBe("compact");

    // Unfolded portrait crosses the Android medium width.
    await ui.resize(600, 900);
    expect(ui.variant()).toBe("medium");
    expect(ui.split()).toBe("true");

    // Rotated crosses the expanded width.
    await ui.resize(844, 712);
    expect(ui.variant()).toBe("expanded");

    // A split-screen half falls back to compact.
    await ui.resize(500, 900);
    expect(ui.variant()).toBe("compact");
    expect(ui.split()).toBe("false");
  } finally {
    await ui.dispose();
  }
});

test("native window metrics win over the RN dimensions", async () => {
  const ui = await renderWindow(360, 840);
  try {
    env.metrics = {
      width: 844,
      height: 712,
      horizontalSizeClass: "regular",
      verticalBarEdge: "none",
      safeArea: { top: 0, bottom: 0, left: 0, right: 0 },
      reservedRegions: [],
    };
    await ui.resize(360, 840);
    expect(ui.variant()).toBe("expanded");
  } finally {
    await ui.dispose();
  }
});
