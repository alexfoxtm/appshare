/**
 * An empty file list and a failed one are different states: the failure names
 * the error and offers a retry, while the empty list says whether a search or
 * the workspace produced it.
 */

import type { ProjectEntry } from "@t3tools/contracts";
import { act, useState, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
  View: ({
    children,
    accessibilityElementsHidden,
    importantForAccessibility,
  }: {
    children?: ReactNode;
    accessibilityElementsHidden?: boolean;
    importantForAccessibility?: string;
  }) => (
    <div
      data-a11y-hidden={accessibilityElementsHidden ? "true" : undefined}
      data-important={importantForAccessibility}
    >
      {children}
    </div>
  ),
  RefreshControl: () => null,
  Pressable: ({
    children,
    onPress,
    accessibilityLabel,
    accessibilityState,
  }: {
    children?: ReactNode;
    onPress: () => void;
    accessibilityLabel?: string;
    accessibilityState?: { selected?: boolean; expanded?: boolean };
  }) => (
    <button
      aria-label={accessibilityLabel}
      aria-expanded={accessibilityState?.expanded}
      aria-selected={accessibilityState?.selected}
      onClick={onPress}
    >
      {children}
    </button>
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
vi.mock("../../components/ui/AppSymbol", () => ({
  SymbolView: ({ name }: { name: string }) => <span data-symbol={name} />,
}));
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
  directoryErrors: new Map<string, string>(),
  isPending: false,
  isRefreshing: false,
  searchQuery: "",
  searchResultPaths: null,
  searchTruncated: false,
  selectedPath: null,
  loadedDirectories: new Set<string>(),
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
    button(name: string) {
      const button = [...container.querySelectorAll("button")].find(
        (candidate) => candidate.getAttribute("aria-label") === name,
      );
      if (!button) throw new Error(`No button named ${name}`);
      return button;
    },
    async press(label: string) {
      const button = [...container.querySelectorAll("button")].find(
        (candidate) => candidate.textContent === label,
      );
      if (!button) throw new Error(`No button labeled ${label}`);
      await act(async () => button.click());
    },
    async render(overrides: Partial<Props>) {
      await act(async () => root.render(<FileTreeBrowser {...baseProps} {...overrides} />));
    },
    async renderElement(element: ReactNode) {
      await act(async () => root.render(element));
    },
    async dispose() {
      await act(async () => root.unmount());
      container.remove();
    },
  };
}

const treeEntries: ReadonlyArray<ProjectEntry> = [
  { path: "photos", kind: "directory" },
  { path: "photos/one.png", kind: "file" },
  { path: "notes.txt", kind: "file" },
];

function ExpandableTree(props: Partial<Props>) {
  const [expandedPaths, setExpandedPaths] = useState<ReadonlySet<string>>(() => new Set());
  return (
    <FileTreeBrowser
      {...baseProps}
      {...props}
      expandedPaths={expandedPaths}
      setExpandedPaths={(update) => setExpandedPaths((current) => update(current))}
    />
  );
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

it("shows a failed subfolder's error, and Try Again reloads that folder", async () => {
  const ui = setup();
  const onLoadDirectory = vi.fn();
  try {
    await ui.render({
      entries: [
        { path: "docs", kind: "directory" },
        { path: "docs/nested", kind: "directory" },
      ],
      expandedPaths: new Set(["docs", "docs/nested"]),
      directoryErrors: new Map([["docs/nested", "Permission denied"]]),
      onLoadDirectory,
    });
    expect(ui.text()).toContain("Couldn't open this folder");
    expect(ui.text()).toContain("Permission denied");

    onLoadDirectory.mockClear();
    await ui.press("Try Again");

    expect(onLoadDirectory).toHaveBeenCalledOnce();
    expect(onLoadDirectory).toHaveBeenCalledWith("docs/nested", true);
  } finally {
    await ui.dispose();
  }
});

it("keeps a failed folder's error hidden while the folder is collapsed", async () => {
  const ui = setup();
  try {
    await ui.render({
      entries: [{ path: "docs", kind: "directory" }],
      directoryErrors: new Map([["docs", "Permission denied"]]),
    });
    expect(ui.text()).toContain("docs");
    expect(ui.text()).not.toContain("Couldn't open this folder");
    expect(ui.text()).not.toContain("Permission denied");
  } finally {
    await ui.dispose();
  }
});

it("loads folders the search has not opened yet, and waits before saying no files were found", async () => {
  const ui = setup();
  const onLoadDirectory = vi.fn();
  try {
    await ui.render({
      entries: [{ path: "photos", kind: "directory" }],
      onLoadDirectory,
    });
    expect(onLoadDirectory).not.toHaveBeenCalled();

    await ui.render({
      entries: [{ path: "photos", kind: "directory" }],
      searchQuery: "one",
      searchResultPaths: new Set(),
      onLoadDirectory,
    });
    expect(onLoadDirectory).toHaveBeenCalledWith("photos");
    expect(ui.text()).not.toContain("No files found");

    await ui.render({
      entries: [{ path: "photos", kind: "directory" }],
      searchQuery: "one",
      searchResultPaths: new Set(),
      loadingDirectories: new Set(["photos"]),
      onLoadDirectory,
    });
    expect(onLoadDirectory).toHaveBeenCalledTimes(1);
    expect(ui.text()).not.toContain("No files found");

    await ui.render({
      entries: [
        { path: "photos", kind: "directory" },
        { path: "photos/one.png", kind: "file" },
      ],
      searchQuery: "one",
      searchResultPaths: new Set(["photos/one.png"]),
      loadedDirectories: new Set(["photos"]),
      onLoadDirectory,
    });
    expect(ui.button("one.png")).toBeTruthy();
    expect(onLoadDirectory).toHaveBeenCalledTimes(1);
  } finally {
    await ui.dispose();
  }
});

it("does not request a folder that is loading or loaded during a search", async () => {
  const ui = setup();
  const onLoadDirectory = vi.fn();
  try {
    await ui.render({
      entries: [
        { path: "a", kind: "directory" },
        { path: "b", kind: "directory" },
      ],
      searchQuery: "one",
      searchResultPaths: new Set(),
      loadingDirectories: new Set(["a", "b"]),
      onLoadDirectory,
    });
    expect(onLoadDirectory).not.toHaveBeenCalled();

    await ui.render({
      entries: [
        { path: "a", kind: "directory" },
        { path: "a/one.png", kind: "file" },
        { path: "b", kind: "directory" },
      ],
      searchQuery: "one",
      searchResultPaths: new Set(["a/one.png"]),
      loadedDirectories: new Set(["a"]),
      loadingDirectories: new Set(["b"]),
      onLoadDirectory,
    });
    expect(onLoadDirectory).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});

it("keeps a matched folder's children, not its collapsed subtree, without touching expansion", async () => {
  const ui = setup();
  const setExpandedPaths = vi.fn();
  try {
    await ui.render({
      entries: [
        { path: "docs", kind: "directory" },
        { path: "docs/readme.txt", kind: "file" },
        { path: "docs/nested", kind: "directory" },
        { path: "docs/nested/deep.txt", kind: "file" },
      ],
      setExpandedPaths,
      searchQuery: "docs",
      searchResultPaths: new Set(["docs"]),
      loadedDirectories: new Set(["docs", "docs/nested"]),
    });
    expect(ui.button("docs")).toBeTruthy();
    expect(ui.button("readme.txt")).toBeTruthy();
    expect(ui.button("nested")).toBeTruthy();
    expect(() => ui.button("deep.txt")).toThrow();
    expect(setExpandedPaths).not.toHaveBeenCalled();
  } finally {
    await ui.dispose();
  }
});

it("keeps a failed folder visible with its error during a search that does not match it", async () => {
  const ui = setup();
  const onLoadDirectory = vi.fn();
  try {
    await ui.render({
      entries: [{ path: "docs", kind: "directory" }],
      directoryErrors: new Map([["docs", "Permission denied"]]),
      searchQuery: "one",
      searchResultPaths: new Set(),
      onLoadDirectory,
    });
    expect(ui.text()).toContain("docs");
    expect(ui.text()).toContain("Couldn't open this folder");
    expect(ui.text()).toContain("Permission denied");
    expect(ui.text()).toContain("Try Again");
    expect(ui.text()).not.toContain("No files found");

    await ui.press("Try Again");
    expect(onLoadDirectory).toHaveBeenLastCalledWith("docs", true);
  } finally {
    await ui.dispose();
  }
});

it("keeps an empty folder that loaded fine empty, without an error", async () => {
  const ui = setup();
  try {
    await ui.render({
      entries: [{ path: "docs", kind: "directory" }],
      expandedPaths: new Set(["docs"]),
    });
    expect(ui.text()).toContain("docs");
    expect(ui.text()).not.toContain("Couldn't open this folder");
    expect(ui.text()).not.toContain("Files unavailable");
  } finally {
    await ui.dispose();
  }
});

it("reads a folder's name and open state, and a file's name without one", async () => {
  const ui = setup();
  try {
    await ui.renderElement(<ExpandableTree entries={treeEntries} selectedPath="notes.txt" />);

    const folder = ui.button("photos");
    expect(folder.getAttribute("aria-expanded")).toBe("false");
    expect(folder.querySelector('[data-symbol="chevron.right"]')).not.toBeNull();

    await act(async () => folder.click());

    expect(ui.button("photos").getAttribute("aria-expanded")).toBe("true");
    expect(ui.button("photos").querySelector('[data-symbol="chevron.down"]')).not.toBeNull();

    const file = ui.button("one.png");
    expect(file.hasAttribute("aria-expanded")).toBe(false);
    expect(file.getAttribute("aria-selected")).toBe("false");

    const selectedFile = ui.button("notes.txt");
    expect(selectedFile.hasAttribute("aria-expanded")).toBe(false);
    expect(selectedFile.getAttribute("aria-selected")).toBe("true");

    for (const row of [ui.button("photos"), file, selectedFile]) {
      for (const icon of row.querySelectorAll("[data-symbol]")) {
        expect(icon.closest('[data-a11y-hidden="true"]')).not.toBeNull();
        expect(icon.closest('[data-important="no-hide-descendants"]')).not.toBeNull();
      }
    }
  } finally {
    await ui.dispose();
  }
});
