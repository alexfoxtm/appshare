import { expect, it } from "vite-plus/test";

import { sampleAgeDurationText } from "./durationText";

it.each([
  { ms: 800, expected: "800 ms" },
  { ms: 5_000, expected: "5000 ms" },
  { ms: 9_999.4, expected: "9999 ms" },
  { ms: 9_999.6, expected: "10 s" },
  { ms: 59_000, expected: "59 s" },
  { ms: 59_600, expected: "1 min" },
  { ms: 3_540_000, expected: "59 min" },
  { ms: 3_599_999, expected: "1 h" },
])("sample age $ms ms reads $expected", ({ ms, expected }) => {
  expect(sampleAgeDurationText(ms)).toBe(expected);
});
