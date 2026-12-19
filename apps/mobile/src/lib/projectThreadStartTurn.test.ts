/**
 * The new-thread title seed and its truncation: short prompts pass through,
 * a long one cuts at 69 (68 when 69 would split a surrogate pair), a cut
 * prefix is trimmed, and a draft with only attachments titles by their count.
 */

import { describe, expect, test } from "vite-plus/test";

import { deriveThreadTitleFromPrompt, deriveUnsentThreadTitle } from "./projectThreadStartTurn";

describe("deriveThreadTitleFromPrompt", () => {
  test.each([
    { name: "empty", value: "", expected: "New thread" },
    { name: "blank", value: " ", expected: "New thread" },
    { name: "short title", value: "short title", expected: "short title" },
    { name: "72 stays whole", value: "x".repeat(72), expected: "x".repeat(72) },
    { name: "73 cuts at 69", value: "x".repeat(73), expected: `${"x".repeat(69)}...` },
    {
      // The emoji's surrogate pair sits at 68-69, so the cut backs off to 68.
      name: "surrogate pair is not split",
      value: "a".repeat(68) + "👍" + "b".repeat(10),
      expected: `${"a".repeat(68)}...`,
    },
    {
      // The space at the cut is dropped with the trimmed prefix.
      name: "space at the cut is dropped",
      value: "a".repeat(68) + " " + "b".repeat(10),
      expected: `${"a".repeat(68)}...`,
    },
    {
      // Pinned current answer: NFC composes "e" + U+0301 into "é" before the cut,
      // so the cut keeps the composed "é", not a bare "e" with the mark dropped.
      name: "combining mark composes before the cut",
      value: "a".repeat(68) + "e" + "\u0301" + "b".repeat(10),
      expected: `${"a".repeat(68)}\u00e9...`,
    },
  ])("$name", ({ value, expected }) => {
    expect(deriveThreadTitleFromPrompt(value)).toBe(expected);
  });
});

describe("deriveUnsentThreadTitle", () => {
  test.each([
    {
      name: "text wins over attachments",
      text: "hello world",
      attachments: [{}, {}],
      expected: "hello world",
    },
    {
      name: "blank text titles by attachment count",
      text: " ",
      attachments: [{}, {}, {}],
      expected: "3 attachments",
    },
    { name: "one attachment", text: "", attachments: [{}], expected: "1 attachment" },
    { name: "nothing yet", text: "", attachments: [], expected: "New thread" },
    {
      name: "long text truncates with an attachment",
      text: "x".repeat(73),
      attachments: [{}],
      expected: `${"x".repeat(69)}...`,
    },
  ])("$name", ({ text, attachments, expected }) => {
    expect(deriveUnsentThreadTitle({ text, attachments })).toBe(expected);
  });
});
