import { describe, expect, it } from "vite-plus/test";

import { buildGhosttyThemeConfig, type TerminalTheme } from "./terminalTheme";

const THEME: TerminalTheme = {
  background: "#0a0a0a",
  foreground: "#adadb1",
  mutedForeground: "#8e8e95",
  border: "#2e2e30",
  cursorForeground: "#009fff",
  cursorBackground: "#0a0a0a",
  palette: [
    "#141415",
    "#ff2e3f",
    "#0dbe4e",
    "#ffca00",
    "#009fff",
    "#c635e4",
    "#08c0ef",
    "#c6c6c8",
    "#1f1f21",
    "#ff5c6a",
    "#2bd45f",
    "#ffd633",
    "#33b1ff",
    "#d358f0",
    "#2ad4ff",
    "#e0e0e2",
  ],
};

const BASE_CONFIG = [
  "background = #0a0a0a",
  "foreground = #adadb1",
  "cursor-color = #009fff",
  "cursor-text = #0a0a0a",
  "palette = 0=#141415",
  "palette = 1=#ff2e3f",
  "palette = 2=#0dbe4e",
  "palette = 3=#ffca00",
  "palette = 4=#009fff",
  "palette = 5=#c635e4",
  "palette = 6=#08c0ef",
  "palette = 7=#c6c6c8",
  "palette = 8=#1f1f21",
  "palette = 9=#ff5c6a",
  "palette = 10=#2bd45f",
  "palette = 11=#ffd633",
  "palette = 12=#33b1ff",
  "palette = 13=#d358f0",
  "palette = 14=#2ad4ff",
  "palette = 15=#e0e0e2",
  "",
].join("\n");

type Case = {
  label: string;
  theme: TerminalTheme;
  expected: string;
};

const cases: Case[] = [
  {
    label: "formats the header and every palette row, ending with one newline",
    theme: THEME,
    expected: BASE_CONFIG,
  },
  {
    label: "different cursor colors change only the cursor-color and cursor-text lines",
    theme: { ...THEME, cursorForeground: "#ff5f00", cursorBackground: "#123456" },
    expected: BASE_CONFIG.replace("cursor-color = #009fff", "cursor-color = #ff5f00").replace(
      "cursor-text = #0a0a0a",
      "cursor-text = #123456",
    ),
  },
  {
    label: "an empty palette keeps only the header and the trailing newline",
    theme: { ...THEME, palette: [] as unknown as TerminalTheme["palette"] },
    expected: [
      "background = #0a0a0a",
      "foreground = #adadb1",
      "cursor-color = #009fff",
      "cursor-text = #0a0a0a",
      "",
    ].join("\n"),
  },
];

describe("buildGhosttyThemeConfig", () => {
  it.each(cases)("$label", ({ theme, expected }) => {
    expect(buildGhosttyThemeConfig(theme)).toBe(expected);
  });

  it.each([
    ["mutedForeground", THEME.mutedForeground],
    ["border", THEME.border],
  ] as const)("never emits %s", (_field, color) => {
    expect(buildGhosttyThemeConfig(THEME)).not.toContain(color);
  });
});
