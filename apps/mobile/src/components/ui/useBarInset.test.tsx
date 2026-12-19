/**
 * Pins the bar, overlap and sheet insets by platform; Android rows run under
 * T3_MOBILE_TEST_PLATFORM=android because the react project compiles Platform.OS per platform.
 */

import { act } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, expect, it, vi } from "vite-plus/test";

import { IOS_NAV_BAR_HEIGHT } from "../../lib/layoutMetrics";

const isAndroid = process.env.T3_MOBILE_TEST_PLATFORM === "android";

const state = vi.hoisted(() => ({
  insets: { top: 0, bottom: 0, left: 0, right: 0 },
  columnSafeArea: null as null | { top: number; bottom: number; left: number; right: number },
  headerHeight: undefined as number | undefined,
  toolbar: { paddingTop: 0, height: 0, paddingBottom: 0 },
  splitView: false,
  nativeMailSearchToolbar: false,
}));

vi.mock("react-native", () => ({
  Platform: {
    OS: process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios",
  },
}));

vi.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => state.insets,
}));

vi.mock("../../native/native-layout-metrics", () => ({
  useNativeColumnLayoutMetrics: () =>
    state.columnSafeArea === null ? null : { safeArea: state.columnSafeArea },
}));

vi.mock("../../native/use-native-mail-search-toolbar", () => ({
  useNativeMailSearchToolbar: () => state.nativeMailSearchToolbar,
}));

vi.mock("../../features/layout/adaptive-workspace-context", () => ({
  useAdaptiveWorkspaceLayout: () => ({ layout: { usesSplitView: state.splitView } }),
}));

// The real module's value: the bottom search toolbar's content inset.
vi.mock("../../features/layout/native-mail-search-toolbar", () => ({
  NATIVE_MAIL_SEARCH_TOOLBAR_CONTENT_INSET: 56,
}));

vi.mock("./useToolbarLayout", () => ({
  useToolbarLayout: () => state.toolbar,
}));

vi.mock("@react-navigation/elements", async () => {
  const React = await import("react");
  return { HeaderHeightContext: React.createContext<number | undefined>(undefined) };
});

import { HeaderHeightContext } from "@react-navigation/elements";

import type { AppBarSearch } from "./AppBar.types";
import {
  useBarInset,
  useBarOverlap,
  useContentBottomInset,
  useContentTopInset,
  useSearchToolbarInset,
  useSheetContentBottomInset,
  useUnadjustedBottomInset,
} from "./useBarInset";

beforeEach(() => {
  state.insets = { top: 0, bottom: 0, left: 0, right: 0 };
  state.columnSafeArea = null;
  state.headerHeight = undefined;
  state.toolbar = { paddingTop: 0, height: 0, paddingBottom: 0 };
  state.splitView = false;
  state.nativeMailSearchToolbar = false;
});

/** Mounts one hook under the header context, reads its value and unmounts it. */
async function measure<T>(hook: () => T): Promise<T> {
  vi.stubGlobal("IS_REACT_ACT_ENVIRONMENT", true);
  const container = document.createElement("div");
  const root = createRoot(container);
  const result = { current: undefined as T };
  function Probe() {
    result.current = hook();
    return null;
  }
  function Wrapper() {
    return (
      <HeaderHeightContext.Provider value={state.headerHeight}>
        <Probe />
      </HeaderHeightContext.Provider>
    );
  }
  await act(async () => root.render(<Wrapper />));
  const value = result.current;
  await act(async () => root.unmount());
  vi.unstubAllGlobals();
  return value;
}

function search(overrides: Partial<AppBarSearch> = {}): AppBarSearch {
  return { value: "", onChangeText: () => undefined, placeholder: "Search", ...overrides };
}

it.skipIf(isAndroid)(
  "on iOS the bar inset is the header height, then the column's top safe area, then the safe area plus the nav bar",
  async () => {
    state.insets = { top: 20, bottom: 0, left: 0, right: 0 };
    state.columnSafeArea = { top: 60, bottom: 0, left: 0, right: 0 };
    state.headerHeight = 100;

    expect(await measure(useBarInset)).toBe(100);

    state.headerHeight = undefined;
    expect(await measure(useBarInset)).toBe(60);

    state.columnSafeArea = null;
    expect(await measure(useBarInset)).toBe(20 + IOS_NAV_BAR_HEIGHT);
  },
);

it.skipIf(!isAndroid)(
  "on Android the bar inset is the toolbar's top padding, height and bottom padding, ignoring the header",
  async () => {
    state.insets = { top: 20, bottom: 0, left: 0, right: 0 };
    state.columnSafeArea = { top: 60, bottom: 0, left: 0, right: 0 };
    state.headerHeight = 100;
    state.toolbar = { paddingTop: 24, height: 56, paddingBottom: 7 };

    expect(await measure(useBarInset)).toBe(87);
  },
);

it.skipIf(isAndroid)("the bar overlap is the bar inset on iOS", async () => {
  state.headerHeight = 100;
  expect(await measure(useBarOverlap)).toBe(100);
});

it.skipIf(!isAndroid)("the bar overlap is 0 on Android", async () => {
  state.toolbar = { paddingTop: 24, height: 56, paddingBottom: 7 };
  expect(await measure(useBarOverlap)).toBe(0);
});

it.skipIf(isAndroid)(
  "the content insets prefer the column metrics over the safe-area insets on iOS",
  async () => {
    state.insets = { top: 20, bottom: 10, left: 0, right: 0 };
    state.columnSafeArea = { top: 60, bottom: 34, left: 0, right: 0 };

    expect(await measure(useContentTopInset)).toBe(60);
    expect(await measure(useContentBottomInset)).toBe(34);

    state.columnSafeArea = null;
    expect(await measure(useContentTopInset)).toBe(20);
    expect(await measure(useContentBottomInset)).toBe(10);
  },
);

it.skipIf(!isAndroid)("the content insets are 0 on Android", async () => {
  state.insets = { top: 20, bottom: 10, left: 0, right: 0 };
  state.columnSafeArea = { top: 60, bottom: 34, left: 0, right: 0 };

  expect(await measure(useContentTopInset)).toBe(0);
  expect(await measure(useContentBottomInset)).toBe(0);
});

it("the search toolbar inset is 0 without search or without the native toolbar", async () => {
  state.nativeMailSearchToolbar = true;
  expect(await measure(() => useSearchToolbarInset(undefined))).toBe(0);

  state.nativeMailSearchToolbar = false;
  expect(await measure(() => useSearchToolbarInset(search({ compactToolbar: true })))).toBe(0);
});

it("the search toolbar inset follows a compact toolbar or a layout without split view", async () => {
  state.nativeMailSearchToolbar = true;

  expect(await measure(() => useSearchToolbarInset(search({ compactToolbar: true })))).toBe(56);

  state.splitView = true;
  expect(await measure(() => useSearchToolbarInset(search({ compactToolbar: true })))).toBe(56);
  expect(await measure(() => useSearchToolbarInset(search({ compactToolbar: false })))).toBe(0);
  expect(await measure(() => useSearchToolbarInset(search()))).toBe(0);

  state.splitView = false;
  expect(await measure(() => useSearchToolbarInset(search()))).toBe(56);
});

it.skipIf(isAndroid)(
  "a sheet's content bottom inset is the bottom safe area plus 8 on iOS",
  async () => {
    state.insets = { top: 0, bottom: 10, left: 0, right: 0 };
    state.columnSafeArea = { top: 0, bottom: 34, left: 0, right: 0 };
    expect(await measure(useSheetContentBottomInset)).toBe(42);

    state.columnSafeArea = null;
    expect(await measure(useSheetContentBottomInset)).toBe(18);
  },
);

it.skipIf(!isAndroid)(
  "a sheet's content bottom inset is max(bottom, 18) + 18 on Android",
  async () => {
    state.insets = { top: 0, bottom: 10, left: 0, right: 0 };
    expect(await measure(useSheetContentBottomInset)).toBe(36);

    state.insets = { top: 0, bottom: 24, left: 0, right: 0 };
    expect(await measure(useSheetContentBottomInset)).toBe(42);
  },
);

it.skipIf(isAndroid)("the unadjusted bottom inset is 0 on iOS", async () => {
  state.insets = { top: 0, bottom: 24, left: 0, right: 0 };
  expect(await measure(useUnadjustedBottomInset)).toBe(0);
});

it.skipIf(!isAndroid)("the unadjusted bottom inset is Android's bottom safe area", async () => {
  state.insets = { top: 0, bottom: 24, left: 0, right: 0 };
  expect(await measure(useUnadjustedBottomInset)).toBe(24);
});
