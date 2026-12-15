import { expect, it } from "vite-plus/test";

import {
  fallbackGlyphForCodepoint,
  isNerdFontCodepoint,
  monoFontCoversNerdGlyphs,
  renderPromptToCells,
  replaceNerdFontGlyphs,
  resolvePromptCellColors,
  rgbToHex,
  TERMINAL_NERD_FONT_FAMILY,
} from "./terminalPromptCells";

/**
 * The owner's failing prompt, reduced to a fixture: a powerlevel10k-style
 * segment with a truecolour background, a powerline separator, a 256-colour
 * segment, then a second line with an inverse-highlighted "~" block and the
 * input cursor. Parses to two rows with the cursor resting after "$ ".
 */
const PROMPT_FIXTURE =
  "\u001b[48;2;0;135;255m\u001b[38;2;10;14;28m ~/proj \u001b[38;2;0;135;255m\u001b[48;2;30;34;48m" +
  "\u001b[38;5;10m ✓ \u001b[0m\u001b[38;2;0;159;255m\u001b[0m\r\n" +
  "\u001b[7m~\u001b[27m \u001b[1m$\u001b[0m ";

it("maps the powerline codepoints to documented fallbacks", () => {
  expect(fallbackGlyphForCodepoint(0xe0b0)).toBe("▶");
  expect(fallbackGlyphForCodepoint(0xe0b1)).toBe("›");
  expect(fallbackGlyphForCodepoint(0xe0b2)).toBe("◀");
  expect(fallbackGlyphForCodepoint(0xe0b3)).toBe("‹");
  expect(fallbackGlyphForCodepoint(0xe0a0)).toBe("*");
  expect(fallbackGlyphForCodepoint(0xe0a2)).toBe("=");
  expect(fallbackGlyphForCodepoint(0xf00c)).toBe("✓");
  expect(fallbackGlyphForCodepoint(0xf00d)).toBe("✗");
  // An unmapped Nerd Font codepoint degrades to a marker, never tofu.
  expect(fallbackGlyphForCodepoint(0xe700)).toBe("?");
  // Ordinary text, including non-Nerd symbols prompts use, needs no fallback.
  expect(fallbackGlyphForCodepoint("A".codePointAt(0)!)).toBeNull();
  expect(fallbackGlyphForCodepoint("❯".codePointAt(0)!)).toBeNull();
  expect(fallbackGlyphForCodepoint("~".codePointAt(0)!)).toBeNull();
});

it("detects Nerd Font codepoints and leaves other text alone", () => {
  expect(isNerdFontCodepoint(0xe0b0)).toBe(true);
  expect(isNerdFontCodepoint(0xf013)).toBe(true);
  expect(isNerdFontCodepoint(0x23fb)).toBe(true);
  expect(isNerdFontCodepoint("❯".codePointAt(0)!)).toBe(false);
  expect(replaceNerdFontGlyphs(" ~/proj ✓")).toBe("▶ ~/proj ✓");
  expect(replaceNerdFontGlyphs("plain $ ")).toBe("plain $ ");
  expect(monoFontCoversNerdGlyphs(TERMINAL_NERD_FONT_FAMILY)).toBe(true);
  expect(monoFontCoversNerdGlyphs("ui-monospace")).toBe(false);
  expect(monoFontCoversNerdGlyphs(undefined)).toBe(false);
});

it("parses truecolour and 256-colour SGR without dropping PUA glyphs", () => {
  const frame = renderPromptToCells(PROMPT_FIXTURE);
  expect(frame.rows.length).toBe(2);
  const first = frame.rows[0]!;
  const text = first.map((cell) => cell.char).join("");
  // The separators survive parsing: a renderer with Meslo draws them, and a
  // fallback surface maps them via POWERLINE_GLYPH_FALLBACKS, but the grid
  // itself must never lose them.
  expect(text).toContain("");
  expect(text).toContain("✓");
  const separator = first.find((cell) => cell.char === "")!;
  expect(separator.foreground).toEqual({ r: 0, g: 135, b: 255 });
  expect(separator.background).toEqual({ r: 30, g: 34, b: 48 });
  const check = first.find((cell) => cell.char === "✓")!;
  expect(check.foreground).toEqual({ r: 0, g: 255, b: 0 });
  expect(rgbToHex(check.foreground!)).toBe("#00ff00");
  expect(rgbToHex(separator.background!)).toBe("#1e2230");
});

it("swaps colours for the inverse-highlighted tilde block", () => {
  const frame = renderPromptToCells(PROMPT_FIXTURE);
  const second = frame.rows[1]!;
  const tilde = second[0]!;
  expect(tilde.char).toBe("~");
  expect(tilde.inverse).toBe(true);
  const defaults = {
    foreground: { r: 173, g: 173, b: 177 },
    background: { r: 10, g: 10, b: 10 },
  };
  expect(resolvePromptCellColors(tilde, defaults)).toEqual({
    foreground: defaults.background,
    background: defaults.foreground,
  });
  const plain = second[1]!;
  expect(plain.inverse).toBe(false);
  expect(resolvePromptCellColors(plain, defaults).foreground).toEqual(defaults.foreground);
  const dollar = second[2]!;
  expect(dollar.char).toBe("$");
  expect(dollar.bold).toBe(true);
});

it("rests the cursor after a multiline prompt", () => {
  const frame = renderPromptToCells(PROMPT_FIXTURE);
  expect(frame.cursor).toEqual({ x: 4, y: 1 });
  expect(frame.rows[1]!.map((cell) => cell.char).join("")).toBe("~ $ ");
});

/** Every assigned powerline codepoint, per the Nerd Fonts glyph list. */
const POWERLINE_ASSIGNED: ReadonlyArray<number> = [
  0xe0a0, 0xe0a1, 0xe0a2, 0xe0a3,
  ...Array.from({ length: 0xe0c8 - 0xe0b0 + 1 }, (_, i) => 0xe0b0 + i),
  0xe0ca,
  ...Array.from({ length: 0xe0d2 - 0xe0cc + 1 }, (_, i) => 0xe0cc + i),
  0xe0d4,
];

/** Range gaps Nerd Fonts leaves unassigned (absent from MesloLGS NF too). */
const POWERLINE_UNASSIGNED: ReadonlyArray<number> = [
  ...Array.from({ length: 0xe0af - 0xe0a4 + 1 }, (_, i) => 0xe0a4 + i),
  0xe0c9,
  0xe0cb,
  0xe0d3,
];

it("keeps every powerline separator a real glyph on fallback surfaces", () => {
  expect(POWERLINE_ASSIGNED).toHaveLength(38);
  for (const codepoint of POWERLINE_ASSIGNED) {
    const fallback = fallbackGlyphForCodepoint(codepoint);
    expect(fallback).not.toBeNull();
    // One narrow cell: the substitution must never move the cursor.
    expect([...fallback!]).toHaveLength(1);
    // Never another private-use codepoint: the fallback itself cannot be tofu.
    expect(isNerdFontCodepoint(fallback!.codePointAt(0)!)).toBe(false);
  }
  // Spot-check the shapes stay direction-faithful.
  expect(fallbackGlyphForCodepoint(0xe0a1)).toBe("≡");
  expect(fallbackGlyphForCodepoint(0xe0a3)).toBe("#");
  expect(fallbackGlyphForCodepoint(0xe0b5)).toBe(")");
  expect(fallbackGlyphForCodepoint(0xe0b7)).toBe("(");
  expect(fallbackGlyphForCodepoint(0xe0b9)).toBe("\\");
  expect(fallbackGlyphForCodepoint(0xe0bb)).toBe("/");
  expect(fallbackGlyphForCodepoint(0xe0c0)).toBe("~");
  expect(fallbackGlyphForCodepoint(0xe0c4)).toBe("#");
  expect(fallbackGlyphForCodepoint(0xe0cc)).toBe("o");
  expect(fallbackGlyphForCodepoint(0xe0d2)).toBe("▶");
  expect(fallbackGlyphForCodepoint(0xe0d4)).toBe("◀");
  // Unassigned gaps degrade to the generic marker, never tofu.
  for (const codepoint of POWERLINE_UNASSIGNED) {
    expect(fallbackGlyphForCodepoint(codepoint)).toBe("?");
  }
});

it("degrades any private-use codepoint to a visible marker", () => {
  // Codepoints the bundled Meslo snapshot does not draw: unassigned gaps,
  // ranges newer Nerd Fonts releases added, and the second PUA plane.
  for (const codepoint of [0xe0a5, 0xe0c9, 0xe0d3, 0xe0d5, 0xe6ab, 0xf2e1, 0x100000, 0x10fffd]) {
    expect(isNerdFontCodepoint(codepoint)).toBe(true);
    expect(fallbackGlyphForCodepoint(codepoint)).toBe("?");
  }
  // Covered text still needs no fallback (U+2713 is ordinary text; the
  // private-use U+F00C check maps to the same look on fallback surfaces).
  expect(fallbackGlyphForCodepoint("✓".codePointAt(0)!)).toBeNull();
  expect(fallbackGlyphForCodepoint(0xf00c)).toBe("✓");
  expect(fallbackGlyphForCodepoint("😀".codePointAt(0)!)).toBeNull();
});

it("renders a full-range prompt fixture with no tofu and a correct cursor", () => {
  const uncovered = [0xe0a5, 0xe0d5, 0xf2e1, 0x100000];
  const prompt =
    `✓ ${String.fromCodePoint(...POWERLINE_ASSIGNED)}${String.fromCodePoint(...uncovered)}` +
    "\r\n~ $ ";
  const display = replaceNerdFontGlyphs(prompt);
  // Covered glyphs pass through byte-identical.
  expect(display.startsWith("✓ ")).toBe(true);
  expect(display).toContain("▶");
  expect(display).toContain("~ $ ");
  // Separators keep shapes; only the uncovered codepoints become markers.
  expect([...display].filter((char) => char === "?")).toHaveLength(uncovered.length);
  // No private-use survivor: nothing left that a font without Nerd Font
  // coverage would draw as a tofu box.
  for (const char of display) {
    expect(isNerdFontCodepoint(char.codePointAt(0)!)).toBe(false);
  }
  const frame = renderPromptToCells(display, 400);
  expect(frame.rows.length).toBe(2);
  for (const row of frame.rows) {
    for (const cell of row) {
      expect([...cell.char]).toHaveLength(1);
      expect(isNerdFontCodepoint(cell.char.codePointAt(0)!)).toBe(false);
    }
  }
  expect(frame.rows[0]!.length).toBe(2 + POWERLINE_ASSIGNED.length + uncovered.length);
  expect(frame.rows[1]!.map((cell) => cell.char).join("")).toBe("~ $ ");
  expect(frame.cursor).toEqual({ x: 4, y: 1 });
});
