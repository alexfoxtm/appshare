/**
 * The Duo rail's right band is reserved by the screen that presents it.
 * ConnectionScrollView skips its right edge only for that caller: a sheet keeps
 * both of its local edges, and the Appearance alias shares the same default.
 */

import { act, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import { AppearanceScrollView } from "../settings/appearance/components/AppearanceScrollView.ios";
import { ConnectionScrollView } from "./ConnectionScrollView";

const env = vi.hoisted(() => ({
  duo: true,
  edges: [] as string[][],
  scrollProps: [] as Record<string, unknown>[],
}));

vi.mock("../../components/ui/DuoEdgeRail", () => ({ useDuoEdgeRail: () => env.duo }));
vi.mock("../../components/ui/ScreenScrollView", () => ({
  ScreenScrollView: (props: Record<string, unknown>) => {
    env.scrollProps.push(props);
    return <main data-scroll="true" />;
  },
}));
vi.mock("react-native-safe-area-context", () => ({
  SafeAreaProvider: ({ children }: { readonly children?: ReactNode }) => <div>{children}</div>,
  SafeAreaView: ({
    children,
    edges,
  }: {
    readonly children?: ReactNode;
    readonly edges?: readonly string[];
  }) => {
    env.edges.push([...(edges ?? [])]);
    return <div data-edges={(edges ?? []).join(",")}>{children}</div>;
  },
}));

async function render(ui: ReactElement) {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  await act(async () => root.render(ui));
  return {
    container,
    dispose: async () => {
      await act(async () => root.unmount());
      container.remove();
    },
  };
}

function reset() {
  env.duo = true;
  env.edges.length = 0;
  env.scrollProps.length = 0;
}

test("the presenting Devices list keeps only the left edge on the Duo", async () => {
  reset();
  const ui = await render(<ConnectionScrollView duoRailReserved />);
  try {
    expect(env.edges).toEqual([["left"]]);
    // The opt-in belongs to this wrapper, not to the native scroll view.
    expect(env.scrollProps).toHaveLength(1);
    expect(env.scrollProps[0]).not.toHaveProperty("duoRailReserved");
    expect(env.scrollProps[0]!.contentInsetAdjustmentBehavior).toBe("automatic");
  } finally {
    await ui.dispose();
  }

  // Outside the Duo the rail does not exist; both horizontal edges stay.
  reset();
  env.duo = false;
  const outside = await render(<ConnectionScrollView duoRailReserved />);
  try {
    expect(env.edges).toEqual([["left", "right"]]);
  } finally {
    await outside.dispose();
  }
});

test("a sheet with no rail keeps both local edges on the Duo", async () => {
  reset();
  // PairEnvironmentSheet renders this wrapper inside the sheet: nothing
  // reserves a right band outside it, so both sheet-local edges apply once.
  const ui = await render(<ConnectionScrollView />);
  try {
    expect(env.edges).toEqual([["left", "right"]]);
  } finally {
    await ui.dispose();
  }

  // Appearance on iOS is this same wrapper, and its screen already reserves the
  // band and narrows the local insets: it keeps the default and needs no opt-in.
  expect(AppearanceScrollView).toBe(ConnectionScrollView);
  reset();
  const appearance = await render(<AppearanceScrollView />);
  try {
    expect(env.edges).toEqual([["left", "right"]]);
  } finally {
    await appearance.dispose();
  }
});
