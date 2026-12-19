/**
 * One row per branch of `resolveMarkdownLinkPresentation`: what a tapped link in
 * message markdown becomes. The whole presentation is asserted, so a row cannot
 * pass by agreeing on `kind` alone.
 */

import { expect, test } from "vite-plus/test";

import {
  type MarkdownLinkPresentation,
  normalizeNativeMarkdownUrl,
  resolveMarkdownLinkPresentation,
} from "./markdownLinks";

const threadHref = "t3-thread://v1/mcp:1234";

const cases = [
  [
    "https://example.com/a?b=1",
    { kind: "external", href: "https://example.com/a?b=1", host: "example.com" },
  ],
  // A protocol-relative URL gains `https:` before it is parsed.
  ["//example.com/x", { kind: "external", href: "https://example.com/x", host: "example.com" }],
  // The URL parser lowercases the scheme and host but keeps the path's case.
  [
    "HTTPS://Example.com/A",
    { kind: "external", href: "https://example.com/A", host: "example.com" },
  ],
  [
    "/abs/path/file.ts",
    {
      kind: "file",
      href: "/abs/path/file.ts",
      icon: "typescript",
      label: "file.ts",
      path: "/abs/path/file.ts",
    },
  ],
  [
    "src/app.ts:12:3",
    {
      kind: "file",
      href: "src/app.ts:12:3",
      icon: "typescript",
      label: "app.ts · L12:C3",
      path: "src/app.ts",
      line: 12,
      column: 3,
    },
  ],
  [
    "src/app.ts",
    {
      kind: "file",
      href: "src/app.ts",
      icon: "typescript",
      label: "app.ts",
      path: "src/app.ts",
    },
  ],
  ["mailto:someone@example.com", { kind: "link", href: "mailto:someone@example.com" }],
  ["tel:+15551234", { kind: "link", href: "tel:+15551234" }],
  [threadHref, { kind: "link", href: threadHref }],
  ["not a link at all", { kind: "link", href: null }],
  ["javascript:alert(1)", { kind: "link", href: null }],
  // Not a null link: `parseMarkdownFileLink` reads a file URL as a host path,
  // so `/etc/passwd` is presented as a file the workspace may open.
  [
    "file:///etc/passwd",
    {
      kind: "file",
      href: "file:///etc/passwd",
      icon: "default",
      label: "passwd",
      path: "/etc/passwd",
    },
  ],
] satisfies ReadonlyArray<readonly [string, MarkdownLinkPresentation]>;

test.each(cases)("resolveMarkdownLinkPresentation(%s)", (href, expected) => {
  expect(resolveMarkdownLinkPresentation(href)).toEqual(expected);
});

test("normalizeNativeMarkdownUrl gives protocol-relative URLs a scheme", () => {
  expect(normalizeNativeMarkdownUrl("//x/y")).toBe("https://x/y");
  expect(normalizeNativeMarkdownUrl("https://x/y")).toBe("https://x/y");
});
