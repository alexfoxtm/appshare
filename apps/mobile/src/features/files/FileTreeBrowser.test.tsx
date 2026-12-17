// @vitest-environment jsdom

/**
 * An empty file list and a failed one are different states: the failure names
 * the error and offers a retry, while the empty list says whether a search or
 * the workspace produced it.
 */

import type { ProjectEntry } from "@t3tools/contracts";
import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
  View: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
  RefreshControl: () => null,
  Pressable: ({
    children,
    onPress,
    accessibilityLabel,
  }: {
    children?: ReactNode;
    onPress: () => void;
    accessibilityLabel?: string;
  }) => (
    <button aria-label={accessibilityLabel} onClick={onPress}>
      {children}
    </button>
  ),
}));
vi.mock("gt-react-native", () => ({
  T: ({ children }: { children?: ReactNode }) => <>{children}</>,
  useGT:
    () =>
    (strings: TemplateStringsArray, ...values: unknown[]) =>
      strings.reduce(
        (out, part, index) => out + part + (index < values.length ? String(values[index]) : ""),
        "",
      ),
}));
vi.mock("@legendapp/list/react-native", () => ({
  LegendList: <T,>(props: {
    data: ReadonlyArray<T>;
    keyExtractor: (item: T) => string;
    renderItem: (info: { item: T }) => ReactNode;
    ListHeaderComponent?: ReactNode;
    ListEmptyComponent?: ReactNode;
  }) => (
    <div>
      {props.ListHeaderComponent}
      {props.data.length === 0
        ? props.ListEmptyComponent
        : props.data.map((item) => (
            <div key={props.keyExtractor(item)}>{props.renderItem({ item })}</div>
          ))}
    </div>
  ),
}));
vi.mock("../../native/NativeScrollViewMarker", () => ({
  NativeScrollView: ({ children }: { children?: ReactNode }) => <div>{children}</div>,
}));
vi.mock("../../components/ui/useBarInset", () => ({
  useContentTopInset: () => 0,
  useContentBottomInset: () => 0,
}));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({ label, onPress }: { label: string; onPress: () => void }) => (
    <button onClick={onPress}>{label}</button>
  ),
}));
vi.mock("../../components/ui/AppActivityIndicator", () => ({ AppActivityIndicator: () => null }));
vi.mock("../../components/ui/AppSymbol", () => ({ SymbolView: () => null }));
vi.mock("../../lib/cn", () => ({ cn: () => "" }));

import { FileTreeBrowser } from "./FileTreeBrowser";

type Props = Parameters<typeof FileTreeBrowser>[0];

const entries: ReadonlyArray<ProjectEntry> = [];

const baseProps: Props = {
  revealSelection: () => {},
  expandedPaths: new Set<string>(),
  setExpandedPaths: () => {},
  entries,
  error: null,
  isPending: false,
  isRefreshing: false,
  searchQuery: "",
  searchResultPaths: null,
  searchTruncated: false,
  selectedPath: null,
  loadingDirectories: new Set<string>(),
  onLoadDirectory: () => {},
  onRefresh: () => {},
  onSelectFile: () => {},
};

function setup() {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  return {
    text: () => container.textContent ?? "",
    async render(overrides: Partial<Props>) {
      await act(async () => root.render(<FileTreeBrowser {...baseProps} {...overrides} />));
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
    },
  };
}

it("gives an empty file list and a failed one their own message", async () => {
  const ui = setup();
  try {
    await ui.render({});
    expect(ui.text()).toContain("No files found");
    expect(ui.text()).toContain("The workspace is empty.");
    expect(ui.text()).not.toContain("Files unavailable");

    await ui.render({ error: "Directory unavailable" });
    expect(ui.text()).toContain("Files unavailable");
    expect(ui.text()).toContain("Directory unavailable");
    expect(ui.text()).toContain("Try again");
    expect(ui.text()).not.toContain("No files found");
  } finally {
    await ui.dispose();
  }
});

it("names a search with no matches instead of an empty workspace", async () => {
  const ui = setup();
  try {
    await ui.render({ searchQuery: "nothing", searchResultPaths: new Set() });
    expect(ui.text()).toContain("No files found");
    expect(ui.text()).toContain("Try a different search.");
    expect(ui.text()).not.toContain("The workspace is empty.");
  } finally {
    await ui.dispose();
  }
});
