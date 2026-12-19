/**
 * A failed subfolder keeps its error until a retry of that same folder loads it.
 */

import type { ProjectEntry } from "@t3tools/contracts";
import { act, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { expect, it, vi } from "vite-plus/test";

type BrowserProps = {
  readonly entries: ReadonlyArray<ProjectEntry>;
  readonly error: string | null;
  readonly directoryErrors: ReadonlyMap<string, string>;
  readonly onLoadDirectory: (path: string, retry?: boolean) => void;
};

const mocks = vi.hoisted(() => ({
  listDeviceDirectory: vi.fn(),
  browserProps: null as BrowserProps | null,
  navigation: {
    canGoBack: () => true,
    goBack: () => {},
    navigate: () => {},
  },
}));

vi.mock("@react-navigation/native", () => ({
  useNavigation: () => mocks.navigation,
}));

vi.mock("react-native", async () => {
  const React = await import("react");
  return {
    View: (props: { readonly children?: ReactNode }) =>
      React.createElement("div", null, props.children),
  };
});

vi.mock("../../components/ui/AppBar", () => ({ AppBar: () => null }));
vi.mock("../../components/ui/ScreenContent", () => ({
  ScreenContent: (props: { readonly children?: ReactNode }) => <div>{props.children}</div>,
}));
vi.mock("./FileTreeBrowser", () => ({
  FileTreeBrowser: (props: BrowserProps) => {
    mocks.browserProps = props;
    return (
      <div>
        {props.error ? <span data-root-error>{props.error}</span> : null}
        {[...props.directoryErrors].map(([path, error]) => (
          <span key={path} data-folder-error={path}>
            {error}
          </span>
        ))}
      </div>
    );
  },
}));
vi.mock("./deviceFiles", () => ({ listDeviceDirectory: mocks.listDeviceDirectory }));

import { FilesRouteScreen } from "./FilesRouteScreen";

it("retries only the failed folder and clears its error once it loads", async () => {
  let docsAttempts = 0;
  mocks.listDeviceDirectory.mockImplementation(async (path: string) => {
    if (path === "") {
      return [
        { path: "docs", kind: "directory" },
        { path: "photos", kind: "directory" },
      ];
    }
    if (path === "photos") return [{ path: "photos/a.png", kind: "file" }];
    if (path === "docs") {
      docsAttempts += 1;
      if (docsAttempts === 1) throw new Error("Permission denied");
      return [{ path: "docs/notes.txt", kind: "file" }];
    }
    return [];
  });
  const container = document.createElement("div");
  document.body.append(container);
  const root = createRoot(container);
  try {
    await act(async () => root.render(<FilesRouteScreen />));
    await act(async () => {});

    await act(async () => {
      mocks.browserProps?.onLoadDirectory("photos");
    });
    await act(async () => {});
    await act(async () => {
      mocks.browserProps?.onLoadDirectory("docs");
    });
    await act(async () => {});

    expect(mocks.browserProps?.error).toBeNull();
    expect(mocks.browserProps?.directoryErrors.get("docs")).toBe("Permission denied");
    expect(mocks.browserProps?.directoryErrors.has("photos")).toBe(false);

    mocks.listDeviceDirectory.mockClear();
    await act(async () => {
      mocks.browserProps?.onLoadDirectory("docs", true);
    });
    await act(async () => {});

    expect(mocks.listDeviceDirectory.mock.calls).toEqual([["docs"]]);
    expect(mocks.browserProps?.directoryErrors.size).toBe(0);
    expect(mocks.browserProps?.entries.map((entry) => entry.path).sort()).toEqual([
      "docs",
      "docs/notes.txt",
      "photos",
      "photos/a.png",
    ]);
  } finally {
    await act(async () => root.unmount());
    container.remove();
  }
});
