import { ProjectIconColor, type ProjectIconOverride } from "@t3tools/contracts";
import { projectMonogram } from "@t3tools/shared/projectMonogram";
import { describe, expect, it } from "vite-plus/test";

import {
  countGlyphs,
  projectAutoMonogram,
  projectIconColorClassNames,
  resolveProjectChipIcon,
  resolveProjectIconGlyph,
  resolveProjectIconSymbol,
} from "./projectIcon";

describe("countGlyphs", () => {
  it.each([
    ["", 0],
    ["A", 1],
    ["AB", 2],
    ["e\u0301", 1],
    ["👍", 1],
    // The skin-tone modifier is not \p{M}; Intl.Segmenter is unavailable on Hermes.
    ["👍🏽", 2],
    // Three emoji plus two ZWJ.
    ["👨‍👩‍👧", 5],
    ["🇺🇸", 2],
  ] as const)("%j -> %i glyphs", (text, expected) => {
    expect(countGlyphs(text)).toBe(expected);
  });
});

describe("projectAutoMonogram", () => {
  const myProject = {
    kind: "monogram",
    text: projectMonogram("My Project"),
    color: "red",
  } as const;

  const cases: ReadonlyArray<
    readonly [title: string, expected: ReturnType<typeof projectAutoMonogram>]
  > = [
    ["", null],
    ["   ", null],
    ["a", { kind: "monogram", text: projectMonogram("a"), color: "emerald" }],
    ["My Project", myProject],
    ["  My Project  ", myProject],
  ];

  it.each(cases)("%j", (title, expected) => {
    expect(projectAutoMonogram(title)).toEqual(expected);
  });
});

describe("resolveProjectIconGlyph", () => {
  const cases: ReadonlyArray<
    readonly [
      name: string,
      projectIcon: ProjectIconOverride | null | undefined,
      title: string,
      expected: ReturnType<typeof resolveProjectIconGlyph>,
    ]
  > = [
    ["undefined icon", undefined, "X", null],
    ["null icon", null, "X", null],
    ["emoji", { kind: "emoji", emoji: "🚀" }, "X", { kind: "emoji", emoji: "🚀" }],
    [
      "explicit monogram",
      { kind: "monogram", text: "AB", color: "blue" },
      "X",
      { kind: "monogram", text: "AB", color: "blue" },
    ],
    [
      "lucide falls back to the title monogram in its color",
      { kind: "lucide", name: "rocket", color: "violet" },
      "My Project",
      { kind: "monogram", text: projectMonogram("My Project"), color: "violet" },
    ],
  ];

  it.each(cases)("%s", (_name, projectIcon, title, expected) => {
    expect(resolveProjectIconGlyph(projectIcon, title)).toEqual(expected);
  });
});

describe("resolveProjectIconSymbol", () => {
  const cases: ReadonlyArray<
    readonly [
      name: string,
      projectIcon: ProjectIconOverride | null | undefined,
      expected: ReturnType<typeof resolveProjectIconSymbol>,
    ]
  > = [
    ["undefined icon", undefined, null],
    ["emoji", { kind: "emoji", emoji: "🚀" }, null],
    [
      "mapped lucide name",
      { kind: "lucide", name: "message-square-dashed", color: "teal" },
      { name: "text.bubble", color: "teal" },
    ],
    ["unmapped lucide name", { kind: "lucide", name: "rocket", color: "teal" }, null],
  ];

  it.each(cases)("%s", (_name, projectIcon, expected) => {
    expect(resolveProjectIconSymbol(projectIcon)).toEqual(expected);
  });
});

describe("resolveProjectChipIcon", () => {
  const project = { title: "My Project", workspaceRoot: "/work/app" } as const;
  const anyFavicon = () => "https://mac.example/i.png";
  const automaticMonogram = {
    kind: "monogram",
    text: projectMonogram("My Project"),
    color: "red",
  } as const;

  const cases: ReadonlyArray<
    readonly [
      name: string,
      project: {
        readonly title: string;
        readonly workspaceRoot: string;
        readonly isScratch?: true;
        readonly projectIcon?: ProjectIconOverride | null;
      } | null,
      scratchWorkspaceRoot: string | null,
      faviconUrl: () => string | null,
      expected: ReturnType<typeof resolveProjectChipIcon>,
    ]
  > = [
    ["no project", null, null, () => "https://mac.example/i.png", null],
    ["scratch project flag", { ...project, isScratch: true }, null, anyFavicon, null],
    ["scratch workspace root", project, "/work/app", anyFavicon, null],
    [
      "override beats the favicon",
      { ...project, projectIcon: { kind: "monogram", text: "AB", color: "blue" } },
      null,
      () => "https://mac.example/i.png",
      { kind: "monogram", text: "AB", color: "blue" },
    ],
    [
      "favicon",
      project,
      null,
      () => "https://mac.example/i.png",
      { kind: "favicon", uri: "https://mac.example/i.png" },
    ],
    [
      "fallback favicon marker",
      project,
      null,
      () => "https://mac.example/project-favicon-missing",
      automaticMonogram,
    ],
    ["no favicon", project, null, () => null, automaticMonogram],
    ["empty title", { ...project, title: "" }, null, () => null, null],
  ];

  it.each(cases)("%s", (_name, projectValue, scratchWorkspaceRoot, faviconUrl, expected) => {
    expect(resolveProjectChipIcon(projectValue, scratchWorkspaceRoot, faviconUrl)).toEqual(
      expected,
    );
  });
});

describe("projectIconColorClassNames", () => {
  it.each([
    ["red", { text: "text-red-500", tint: "accent-red-500", background: "bg-red-500/15" }],
  ] as const)("%s", (color, expected) => {
    expect(projectIconColorClassNames(color)).toEqual(expected);
  });

  it("has three non-empty class names for every color", () => {
    for (const color of ProjectIconColor.literals) {
      const classNames = projectIconColorClassNames(color);
      expect([
        color,
        classNames.text.length > 0,
        classNames.tint.length > 0,
        classNames.background.length > 0,
      ]).toEqual([color, true, true, true]);
    }
  });
});
