/**
 * Every row asserts the whole result, because each decision here is precedence:
 * a video file beats an image file, a draft pull request beats an open one, and
 * an unknown kind degrades to the dashed chip instead of a prototype key.
 */

import { describe, expect, it } from "vite-plus/test";

import {
  contextChipIcon,
  contextChipPresentation,
  contextRecordFileName,
} from "./composerChipPresentation";

type PresentationRecord = Parameters<typeof contextChipPresentation>[1];
type Presentation = ReturnType<typeof contextChipPresentation>;
type IconPresentation = Parameters<typeof contextChipIcon>[0];
type IconRef = ReturnType<typeof contextChipIcon>;
type FileNameRecord = Parameters<typeof contextRecordFileName>[0];

const presentationCases = [
  ["image kind", "image", undefined, { accent: "#0090cd", icon: "image" }],
  ["video kind", "video", undefined, { accent: "#d06217", icon: "film" }],
  ["file kind", "file", undefined, { accent: "#0090cd", icon: null }],
  [
    "file whose mime type is an image",
    "file",
    { name: "a.png", mimeType: "image/png" },
    { accent: "#0090cd", icon: "image" },
  ],
  [
    "file whose mime type is a video",
    "file",
    { name: "clip.mp4", mimeType: "video/mp4" },
    { accent: "#d06217", icon: "film" },
  ],
  [
    "file whose mime type is plain text",
    "file",
    { name: "a.txt", mimeType: "text/plain" },
    { accent: "#0090cd", icon: null },
  ],
  [
    "review comment on a pull request",
    "review-comment",
    { sectionId: "pull-request:12" },
    { accent: "#7079e4", icon: "git-pull-request-arrow" },
  ],
  [
    "review comment on an open pull request",
    "review-comment",
    { sectionId: "pull-request:12", pullRequest: { state: "open" } },
    { accent: "#009f6e", icon: "git-pull-request-arrow" },
  ],
  [
    "draft pull request beats open",
    "pull-request",
    { pullRequest: { state: "open", isDraft: true } },
    { accent: "#7f8793", icon: "git-pull-request-draft" },
  ],
  [
    "open pull request",
    "pull-request",
    { pullRequest: { state: "open" } },
    { accent: "#009f6e", icon: "git-pull-request-arrow" },
  ],
  [
    "merged pull request",
    "pull-request",
    { pullRequest: { state: "merged" } },
    { accent: "#8a70dd", icon: "git-merge" },
  ],
  [
    "closed pull request",
    "pull-request",
    { pullRequest: { state: "closed" } },
    { accent: "#d55665", icon: "git-pull-request-closed" },
  ],
  [
    "unknown pull request state falls back to the generic presentation",
    "pull-request",
    { pullRequest: { state: "weird" } },
    { accent: "#7079e4", icon: "git-pull-request-arrow" },
  ],
  [
    "pull request kind without a record",
    "pull-request",
    undefined,
    { accent: "#7079e4", icon: "git-pull-request-arrow" },
  ],
  ["thread kind", "thread", undefined, { accent: "#009c96", icon: "messages-square" }],
  ["environment kind", "environment", undefined, { accent: "#3f9a4f", icon: "server" }],
  ["response kind", "response", undefined, { accent: "#7f8793", icon: null }],
  ["unknown kind", "unknown-kind", undefined, { icon: "circle-dashed" }],
  ["a prototype key is not a kind", "toString", undefined, { icon: "circle-dashed" }],
] satisfies ReadonlyArray<readonly [string, string, PresentationRecord, Presentation]>;

const iconCases = [
  [
    "chip glyph wins over the file name",
    { icon: "terminal" },
    "",
    { kind: "chip", name: "terminal" },
  ],
  ["image file name", { icon: null }, "a.png", { kind: "file", name: "image" }],
  [
    "position suffix is stripped before the extension",
    { icon: null },
    "src/main.ts:12:3",
    { kind: "file", name: "typescript" },
  ],
  ["empty file name", { icon: null }, "", { kind: "file", name: "default" }],
] satisfies ReadonlyArray<readonly [string, IconPresentation, string, IconRef]>;

const fileNameCases = [
  ["no record", undefined, ""],
  ["path", { path: "src/a.ts" }, "src/a.ts"],
  ["name", { name: "a.ts" }, "a.ts"],
  ["path beats name", { path: "src/a.ts", name: "a.ts" }, "src/a.ts"],
  ["a non-string path falls back to name", { path: 42, name: "a.ts" }, "a.ts"],
  ["a non-string name after a path is ignored", { path: "src/a.ts", name: 42 }, "src/a.ts"],
  ["a record with neither", { kind: "thread" }, ""],
] satisfies ReadonlyArray<readonly [string, FileNameRecord, string]>;

describe("contextChipPresentation", () => {
  it.each(presentationCases)("%s", (_label, kind, record, expected) => {
    expect(contextChipPresentation(kind, record)).toEqual(expected);
  });
});

describe("contextChipIcon", () => {
  it.each(iconCases)("%s", (_label, presentation, fileName, expected) => {
    expect(contextChipIcon(presentation, fileName)).toEqual(expected);
  });
});

describe("contextRecordFileName", () => {
  it.each(fileNameCases)("%s", (_label, record, expected) => {
    expect(contextRecordFileName(record)).toEqual(expected);
  });
});
