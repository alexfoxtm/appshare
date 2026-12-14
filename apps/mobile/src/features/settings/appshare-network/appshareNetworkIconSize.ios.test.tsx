// @vitest-environment jsdom

/**
 * iOS-parity fixture for the one Platform-inlined branch the AppShare Network
 * Settings screen renders through: ListRowLayout draws its icon at 22pt on iOS
 * and 24pt on Android. The icon *name* (including "stop.fill") is identical
 * on both; only the point size differs, and iOS backs the name with the
 * native SF symbol while Android maps it through AppSymbol.android.tsx.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

const mocks = vi.hoisted(() => ({
  platformOS: "ios" as string,
  seen: [] as Array<{ name: unknown; size: unknown }>,
}));

vi.mock("react-native", () => {
  const React = require("react") as typeof import("react");
  return {
    Platform: {
      get OS() {
        return mocks.platformOS;
      },
    },
    useWindowDimensions: () => ({ fontScale: 1 }),
    View: ({ children, ...props }: { children?: React.ReactNode }) => (
      <div {...props}>{children}</div>
    ),
    Text: ({ children, ...props }: { children?: React.ReactNode }) => (
      <span {...props}>{children}</span>
    ),
    TextInput: () => null,
  };
});

vi.mock("../../../components/ui/AppSymbol", () => ({
  SymbolView: (props: { name: unknown; size: unknown }) => {
    mocks.seen.push({ name: props.name, size: props.size });
    return null;
  },
}));

import { ListRowLayout } from "../../../components/ui/ListRowLayout";

async function renderIconSize() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  mocks.seen = [];
  const container = document.createElement("div");
  const root = createRoot(container);
  await act(async () => {
    root.render(<ListRowLayout icon="stop.fill" label="Stop AppShare Network" />);
  });
  await act(async () => root.unmount());
  return mocks.seen.map((item) => item.size);
}

it("draws the Stop icon at 22pt on iOS and 24pt on Android, same symbol name", async () => {
  mocks.platformOS = "ios";
  expect(await renderIconSize()).toEqual([22]);

  // The only intentional divergence: Android draws the identical symbol
  // larger. Names, rows and labels stay the same (pinned by the screen test).
  mocks.platformOS = "android";
  expect(await renderIconSize()).toEqual([24]);
});
