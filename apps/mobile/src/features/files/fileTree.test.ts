import type { ProjectEntry } from "@t3tools/contracts";
import { describe, expect, it } from "vite-plus/test";

import { buildFileTree, flattenFileTree, type FileTreeNode } from "./fileTree";

function outline(nodes: ReadonlyArray<FileTreeNode>): ReadonlyArray<string> {
  const lines: string[] = [];
  const walk = (node: FileTreeNode, depth: number): void => {
    const indent = "  ".repeat(depth);
    lines.push(`${indent}${node.kind} ${node.name}${node.ignored ? " ignored" : ""}`);
    for (const child of node.children) {
      walk(child, depth + 1);
    }
  };
  for (const node of nodes) {
    walk(node, 0);
  }
  return lines;
}

type TreeCase = {
  readonly name: string;
  readonly entries: ReadonlyArray<ProjectEntry>;
  readonly expected: ReadonlyArray<string>;
};

describe("buildFileTree", () => {
  it.each<TreeCase>([
    {
      name: "sorts directories before files, ignoring case and reading numbers by value",
      entries: [
        { path: "file10", kind: "file" },
        { path: "Zeta", kind: "directory" },
        { path: "file2", kind: "file" },
        { path: "alpha", kind: "directory" },
        { path: "Beta.txt", kind: "file" },
        { path: "apple.txt", kind: "file" },
      ],
      expected: [
        "directory alpha",
        "directory Zeta",
        "file apple.txt",
        "file Beta.txt",
        "file file2",
        "file file10",
      ],
    },
    {
      name: "sorts every level, not just the root",
      entries: [
        { path: "src/b.ts", kind: "file" },
        { path: "src/a10.ts", kind: "file" },
        { path: "src/nested", kind: "directory" },
        { path: "src/a2.ts", kind: "file" },
      ],
      expected: [
        "directory src",
        "  directory nested",
        "  file a2.ts",
        "  file a10.ts",
        "  file b.ts",
      ],
    },
  ])("$name", ({ entries, expected }) => {
    expect(outline(buildFileTree(entries))).toEqual(expected);
  });

  it.each<TreeCase>([
    {
      name: "creates each directory a deep file entry passes through",
      entries: [{ path: "photos/2024/one.png", kind: "file" }],
      expected: ["directory photos", "  directory 2024", "    file one.png"],
    },
    {
      name: "keeps a directory listed after its files",
      entries: [
        { path: "photos/one.png", kind: "file" },
        { path: "photos", kind: "directory" },
      ],
      expected: ["directory photos", "  file one.png"],
    },
    {
      name: "keeps an empty directory",
      entries: [{ path: "empty", kind: "directory" }],
      expected: ["directory empty"],
    },
  ])("$name", ({ entries, expected }) => {
    expect(outline(buildFileTree(entries))).toEqual(expected);
  });

  it.each<TreeCase>([
    {
      name: "ignores a leading slash",
      entries: [{ path: "/notes.txt", kind: "file" }],
      expected: ["file notes.txt"],
    },
    {
      name: "ignores a trailing slash",
      entries: [{ path: "photos/", kind: "directory" }],
      expected: ["directory photos"],
    },
    {
      name: "ignores a doubled slash",
      entries: [{ path: "photos//one.png", kind: "file" }],
      expected: ["directory photos", "  file one.png"],
    },
    {
      name: "ignores all of them at once",
      entries: [{ path: "//photos///one.png//", kind: "file" }],
      expected: ["directory photos", "  file one.png"],
    },
    {
      name: "skips an empty path",
      entries: [{ path: "", kind: "file" }],
      expected: [],
    },
  ])("$name", ({ entries, expected }) => {
    expect(outline(buildFileTree(entries))).toEqual(expected);
  });

  it.each<TreeCase>([
    {
      name: "keeps ignored on the leaf file only",
      entries: [{ path: "node_modules/pkg/index.js", kind: "file", ignored: true }],
      expected: ["directory node_modules", "  directory pkg", "    file index.js ignored"],
    },
    {
      name: "keeps ignored on a leaf directory",
      entries: [{ path: "a/b", kind: "directory", ignored: true }],
      expected: ["directory a", "  directory b ignored"],
    },
    {
      name: "marks nothing when the entry is not ignored",
      entries: [{ path: "src/a.ts", kind: "file" }],
      expected: ["directory src", "  file a.ts"],
    },
    {
      name: "does not spread one sibling's ignored to another",
      entries: [
        { path: "a/b/x.ts", kind: "file", ignored: true },
        { path: "a/b/y.ts", kind: "file" },
      ],
      expected: ["directory a", "  directory b", "    file x.ts ignored", "    file y.ts"],
    },
  ])("$name", ({ entries, expected }) => {
    expect(outline(buildFileTree(entries))).toEqual(expected);
  });
});

const flattenTree = buildFileTree([
  { path: "src/a.ts", kind: "file" },
  { path: "src/lib/b.ts", kind: "file" },
  { path: "README.md", kind: "file" },
]);

function visible(
  expanded: ReadonlySet<string>,
  searchResultPaths?: ReadonlySet<string> | null,
): ReadonlyArray<string> {
  return flattenFileTree({
    nodes: flattenTree,
    expanded,
    searchResultPaths: searchResultPaths ?? null,
  }).map(({ node, depth }) => `${depth}:${node.path}`);
}

type FlattenCase = {
  readonly name: string;
  readonly expanded: ReadonlySet<string>;
  readonly searchResultPaths?: ReadonlySet<string> | null;
  readonly expected: ReadonlyArray<string>;
};

describe("flattenFileTree", () => {
  it.each<FlattenCase>([
    {
      name: "shows only the top level while nothing is expanded",
      expanded: new Set(),
      expected: ["0:src", "0:README.md"],
    },
    {
      name: "shows the children of an expanded directory",
      expanded: new Set(["src"]),
      expected: ["0:src", "1:src/lib", "1:src/a.ts", "0:README.md"],
    },
    {
      name: "adds a level per expanded directory",
      expanded: new Set(["src", "src/lib"]),
      expected: ["0:src", "1:src/lib", "2:src/lib/b.ts", "1:src/a.ts", "0:README.md"],
    },
    {
      name: "treats null as no search and keeps plain expansion",
      expanded: new Set(["src"]),
      searchResultPaths: null,
      expected: ["0:src", "1:src/lib", "1:src/a.ts", "0:README.md"],
    },
    {
      name: "treats an empty search set as a search with no results",
      expanded: new Set(["src", "src/lib"]),
      searchResultPaths: new Set(),
      expected: [],
    },
    {
      name: "shows each search match and its ancestors, hiding everything else",
      expanded: new Set(["src", "src/lib"]),
      searchResultPaths: new Set(["src/lib/b.ts"]),
      expected: ["0:src", "1:src/lib", "2:src/lib/b.ts"],
    },
    {
      name: "expands collapsed directories for a search",
      expanded: new Set(),
      searchResultPaths: new Set(["src/lib/b.ts"]),
      expected: ["0:src", "1:src/lib", "2:src/lib/b.ts"],
    },
    {
      name: "shows a matching directory without its children",
      expanded: new Set(),
      searchResultPaths: new Set(["src/lib"]),
      expected: ["0:src", "1:src/lib"],
    },
    {
      name: "shows a matching root file alone",
      expanded: new Set(),
      searchResultPaths: new Set(["README.md"]),
      expected: ["0:README.md"],
    },
    {
      name: "shows nothing for a path that is not in the tree",
      expanded: new Set(["src", "src/lib"]),
      searchResultPaths: new Set(["missing.ts"]),
      expected: [],
    },
  ])("$name", ({ expanded, searchResultPaths, expected }) => {
    expect(visible(expanded, searchResultPaths)).toEqual(expected);
  });
});
