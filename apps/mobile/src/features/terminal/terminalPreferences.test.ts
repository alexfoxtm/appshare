import { describe, expect, it } from "vite-plus/test";

import {
  DEFAULT_TERMINAL_FONT_SIZE,
  MAX_TERMINAL_FONT_SIZE,
  MIN_TERMINAL_FONT_SIZE,
  normalizeTerminalFontSize,
} from "./terminalPreferences";

type Case = {
  label: string;
  value: number | null | undefined;
  expected: number;
};

const cases: Case[] = [
  { label: "the default passes through", value: DEFAULT_TERMINAL_FONT_SIZE, expected: 10.5 },
  { label: "the minimum stays put", value: MIN_TERMINAL_FONT_SIZE, expected: 6 },
  { label: "the maximum stays put", value: MAX_TERMINAL_FONT_SIZE, expected: 14 },
  { label: "a value below the minimum", value: 5, expected: 6 },
  { label: "zero", value: 0, expected: 6 },
  { label: "a negative value", value: -1, expected: 6 },
  { label: "a value above the maximum", value: 15, expected: 14 },
  { label: "null", value: null, expected: 10.5 },
  { label: "undefined", value: undefined, expected: 10.5 },
  { label: "NaN", value: Number.NaN, expected: 10.5 },
  { label: "Infinity", value: Number.POSITIVE_INFINITY, expected: 10.5 },
  { label: "-Infinity", value: Number.NEGATIVE_INFINITY, expected: 10.5 },
  { label: "a quarter step is clamped, not rounded to the 0.5 step", value: 7.25, expected: 7.25 },
];

describe("normalizeTerminalFontSize", () => {
  it.each(cases)("$label", ({ value, expected }) => {
    expect(normalizeTerminalFontSize(value)).toBe(expected);
  });
});
