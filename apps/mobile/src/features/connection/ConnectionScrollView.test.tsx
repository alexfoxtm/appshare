/**
 * ConnectionScrollView keeps its own view's horizontal safe area. A system bar
 * standing on the side is part of that area, so no caller skips an edge.
 */

import { act, type ReactElement, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, test, vi } from "vite-plus/test";

import { AppearanceScrollView } from "../settings/appearance/components/AppearanceScrollView.ios";
import { ConnectionScrollView } from "./ConnectionScrollView";

const env = vi.hoisted(() => ({
  edges: [] as string[][],
  scrollProps: [] as Record<string, unknown>[],
}));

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
  env.edges.length = 0;
  env.scrollProps.length = 0;
}

test("keeps both horizontal edges and hands the scroll view its props", async () => {
  reset();
  const ui = await render(<ConnectionScrollView className="flex-1" />);
  try {
    expect(env.edges).toEqual([["left", "right"]]);
    expect(env.scrollProps).toHaveLength(1);
    expect(env.scrollProps[0]!.contentInsetAdjustmentBehavior).toBe("automatic");
    expect(env.scrollProps[0]!.className).toBe("flex-1");
  } finally {
    await ui.dispose();
  }
});

test("the Appearance alias shares the same wrapper", async () => {
  reset();
  expect(AppearanceScrollView).toBe(ConnectionScrollView);
  const ui = await render(<AppearanceScrollView />);
  try {
    expect(env.edges).toEqual([["left", "right"]]);
  } finally {
    await ui.dispose();
  }
});
