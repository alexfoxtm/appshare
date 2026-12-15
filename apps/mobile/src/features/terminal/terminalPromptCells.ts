/**
 * Powerline prompt handling for the mobile terminal surfaces.
 *
 * The owner's zsh prompt is dense with Nerd Font symbols (powerline
 * separators, branch/lock icons) plus 256-colour and truecolour SGR runs.
 * The bundled MesloLGS NF covers those codepoints (see app.config.ts and
 * `MOBILE_MONO_FONT_FAMILIES`); the platform monospace fonts do not, so they
 * render tofu boxes there. This module documents the symbol fallback used
 * when Meslo is not the active font, and pins the escape-handling contract
 * (SGR colours, inverse video, cursor tracking) a realistic prompt relies on.
 *
 * Coverage inventory (from the MesloLGS-NF-Regular cmap): the bundled font
 * draws every *assigned* Nerd Fonts codepoint in the powerline range
 * U+E0A0-U+E0D4. The only gaps in that range are codepoints Nerd Fonts
 * itself leaves unassigned — U+E0A4-U+E0AF, U+E0C9, U+E0CB and U+E0D3 —
 * which no prompt font draws. A prompt glyph can still miss Meslo when the
 * owner's desktop font is a newer Nerd Fonts release (icons added after this
 * Meslo snapshot, e.g. in U+E0D5-U+E1FF or U+EBEC-U+EFFF), so the fallback
 * below is deliberately general, not per-glyph: the full powerline range
 * keeps its separator shapes, and ANY other private-use codepoint degrades
 * to a visible "?" instead of a tofu box. The native renderers mirror this
 * table (see VTTerminalViewport.swift and TerminalCanvasView.kt) and only
 * substitute glyphs the active font stack actually lacks, so genuinely
 * covered glyphs are never touched.
 *
 * The native iOS/Android renderers own the real VT emulation (libghostty-vt);
 * `renderPromptToCells` is a small test fixture renderer, not a second
 * emulator. It exists so the prompt's exact escape sequence can be asserted
 * cell-by-cell: no dropped PUA glyphs, correct truecolour/256-colour
 * attributes, and the cursor landing after a multiline prompt.
 */

/** The bundled Nerd Font patched monospace; keep aligned with fontFamilies.ts. */
export const TERMINAL_NERD_FONT_FAMILY = "MesloLGS-NF-Regular";

/**
 * Documented fallback for prompt symbols, used on surfaces whose font lacks
 * Nerd Font coverage (the "System" monospace choice, the JS text fallback).
 * Every replacement is a single narrow cell chosen from glyphs both SF Mono
 * and Roboto Mono ship, so the fallback itself can never render tofu and
 * never moves the cursor.
 *
 * The powerline block is covered in full (U+E0A0-U+E0D4, names per the Nerd
 * Fonts glyph list): separators keep a direction-faithful shape instead of
 * collapsing to the generic marker. The range gaps Nerd Fonts leaves
 * unassigned (U+E0A4-U+E0AF, U+E0C9, U+E0CB, U+E0D3 — absent from MesloLGS
 * NF too) intentionally have no entry and fall through to "?".
 */
export const POWERLINE_GLYPH_FALLBACKS: Readonly<Record<number, string>> = {
  0xe0a0: "*", // branch (powerline)
  0xe0a1: "≡", // line number (powerline)
  0xe0a2: "=", // read-only / hostname lock (powerline)
  0xe0a3: "#", // column number (powerline extra)
  0xe0b0: "▶", // right-hand solid separator (powerline)
  0xe0b1: "›", // right-hand thin separator (powerline)
  0xe0b2: "◀", // left-hand solid separator (powerline)
  0xe0b3: "‹", // left-hand thin separator (powerline)
  0xe0b4: ")", // right-hand rounded separator (powerline extra)
  0xe0b5: ")", // right-hand thin rounded separator (powerline extra)
  0xe0b6: "(", // left-hand rounded separator (powerline extra)
  0xe0b7: "(", // left-hand thin rounded separator (powerline extra)
  0xe0b8: "\\", // lower-left triangle (powerline extra)
  0xe0b9: "\\", // backslash separator (powerline extra)
  0xe0ba: "/", // lower-right triangle (powerline extra)
  0xe0bb: "/", // forwardslash separator (powerline extra)
  0xe0bc: "/", // upper-left triangle (powerline extra)
  0xe0bd: "/", // forwardslash separator, redundant (powerline extra)
  0xe0be: "\\", // upper-right triangle (powerline extra)
  0xe0bf: "\\", // backslash separator, redundant (powerline extra)
  0xe0c0: "~", // flame, thick (powerline extra)
  0xe0c1: "~", // flame, thin (powerline extra)
  0xe0c2: "~", // flame, thick mirrored (powerline extra)
  0xe0c3: "~", // flame, thin mirrored (powerline extra)
  0xe0c4: "#", // pixelated squares, small (powerline extra)
  0xe0c5: "#", // pixelated squares, small mirrored (powerline extra)
  0xe0c6: "#", // pixelated squares, big (powerline extra)
  0xe0c7: "#", // pixelated squares, big mirrored (powerline extra)
  0xe0c8: "~", // ice waveform (powerline extra)
  0xe0ca: "~", // ice waveform, mirrored (powerline extra)
  0xe0cc: "o", // honeycomb (powerline extra)
  0xe0cd: "o", // honeycomb outline (powerline extra)
  0xe0ce: "#", // lego separator (powerline extra)
  0xe0cf: "#", // lego separator, thin (powerline extra)
  0xe0d0: "#", // lego block, facing (powerline extra)
  0xe0d1: "#", // lego block, sideways (powerline extra)
  0xe0d2: "▶", // trapezoid, top and bottom (powerline extra)
  0xe0d4: "◀", // trapezoid, top and bottom mirrored (powerline extra)
  0xf00c: "✓", // check (nerd-fonts)
  0xf00d: "✗", // cross (nerd-fonts)
  0xf013: "*", // gear (nerd-fonts)
  0xf07b: "~", // folder (nerd-fonts; "~" already reads as "directory" in a prompt)
};

/** Codepoints the Nerd Fonts patched sets draw from, including the second
 * supplementary private-use plane newer icon releases spill into. */
export function isNerdFontCodepoint(codepoint: number): boolean {
  return (
    (codepoint >= 0xe000 && codepoint <= 0xf8ff) ||
    (codepoint >= 0xf0000 && codepoint <= 0xffffd) ||
    (codepoint >= 0x100000 && codepoint <= 0x10fffd) ||
    // Power symbols (⏻⏼⏽⏾) ship in Symbols Nerd Font, not in system fonts.
    (codepoint >= 0x23fb && codepoint <= 0x23fe)
  );
}

/**
 * The documented replacement for one codepoint, or null when the codepoint
 * needs no fallback. Unknown Nerd Font codepoints map to "?" so a prompt
 * degrades to a visible marker instead of a tofu box.
 */
export function fallbackGlyphForCodepoint(codepoint: number): string | null {
  const mapped = POWERLINE_GLYPH_FALLBACKS[codepoint];
  if (mapped !== undefined) return mapped;
  return isNerdFontCodepoint(codepoint) ? "?" : null;
}

/** Replaces every Nerd Font symbol in text with its documented fallback. */
export function replaceNerdFontGlyphs(text: string): string {
  let out = "";
  for (const char of text) {
    const fallback = fallbackGlyphForCodepoint(char.codePointAt(0) ?? 0);
    out += fallback ?? char;
  }
  return out;
}

/** Whether a React Native font family renders the prompt symbols directly. */
export function monoFontCoversNerdGlyphs(family: string | null | undefined): boolean {
  return family === TERMINAL_NERD_FONT_FAMILY;
}

export interface TerminalCellRgb {
  readonly r: number;
  readonly g: number;
  readonly b: number;
}

export interface TerminalPromptCell {
  readonly char: string;
  readonly foreground: TerminalCellRgb | null;
  /** Null selects the terminal default background. */
  readonly background: TerminalCellRgb | null;
  readonly bold: boolean;
  readonly inverse: boolean;
}

export interface TerminalPromptCursor {
  readonly x: number;
  readonly y: number;
}

export interface TerminalPromptFrame {
  readonly rows: ReadonlyArray<ReadonlyArray<TerminalPromptCell>>;
  readonly cursor: TerminalPromptCursor;
}

/** Standard xterm 256-colour table; indices 0-15 match the base palette. */
const STANDARD_16: ReadonlyArray<TerminalCellRgb> = [
  { r: 0, g: 0, b: 0 },
  { r: 205, g: 0, b: 0 },
  { r: 0, g: 205, b: 0 },
  { r: 205, g: 205, b: 0 },
  { r: 0, g: 0, b: 238 },
  { r: 205, g: 0, b: 205 },
  { r: 0, g: 205, b: 205 },
  { r: 229, g: 229, b: 229 },
  { r: 127, g: 127, b: 127 },
  { r: 255, g: 0, b: 0 },
  { r: 0, g: 255, b: 0 },
  { r: 255, g: 255, b: 0 },
  { r: 92, g: 92, b: 255 },
  { r: 255, g: 0, b: 255 },
  { r: 0, g: 255, b: 255 },
  { r: 255, g: 255, b: 255 },
];

function palette256(index: number): TerminalCellRgb {
  if (index < 16) return STANDARD_16[index]!;
  if (index < 232) {
    const v = index - 16;
    const component = (n: number): number => (n === 0 ? 0 : 55 + 40 * n);
    return {
      r: component(Math.floor(v / 36)),
      g: component(Math.floor((v % 36) / 6)),
      b: component(v % 6),
    };
  }
  const level = 8 + 10 * (index - 232);
  return { r: level, g: level, b: level };
}

export function rgbToHex(color: TerminalCellRgb): string {
  const hex = (n: number): string => n.toString(16).padStart(2, "0");
  return `#${hex(color.r)}${hex(color.g)}${hex(color.b)}`;
}

interface Pen {
  foreground: TerminalCellRgb | null;
  background: TerminalCellRgb | null;
  bold: boolean;
  inverse: boolean;
}

function applySgr(pen: Pen, params: ReadonlyArray<number>): void {
  for (let i = 0; i < params.length; i += 1) {
    const param = params[i] ?? 0;
    if (param === 0) {
      pen.foreground = null;
      pen.background = null;
      pen.bold = false;
      pen.inverse = false;
    } else if (param === 1) {
      pen.bold = true;
    } else if (param === 22) {
      pen.bold = false;
    } else if (param === 7) {
      pen.inverse = true;
    } else if (param === 27) {
      pen.inverse = false;
    } else if (param >= 30 && param <= 37) {
      pen.foreground = STANDARD_16[param - 30]!;
    } else if (param === 39) {
      pen.foreground = null;
    } else if (param >= 40 && param <= 47) {
      pen.background = STANDARD_16[param - 40]!;
    } else if (param === 49) {
      pen.background = null;
    } else if (param >= 90 && param <= 97) {
      pen.foreground = STANDARD_16[param - 90 + 8]!;
    } else if (param >= 100 && param <= 107) {
      pen.background = STANDARD_16[param - 100 + 8]!;
    } else if (param === 38 || param === 48) {
      const mode = params[i + 1];
      if (mode === 5 && params[i + 2] !== undefined) {
        const color = palette256(params[i + 2]! & 0xff);
        if (param === 38) pen.foreground = color;
        else pen.background = color;
        i += 2;
      } else if (
        mode === 2 &&
        params[i + 2] !== undefined &&
        params[i + 3] !== undefined &&
        params[i + 4] !== undefined
      ) {
        const color = {
          r: params[i + 2]! & 0xff,
          g: params[i + 3]! & 0xff,
          b: params[i + 4]! & 0xff,
        };
        if (param === 38) pen.foreground = color;
        else pen.background = color;
        i += 4;
      }
    }
  }
}

/**
 * Renders an escape-sequence prompt into cells plus the resting cursor, for
 * fixture assertions. Handles SGR colours (16/256/truecolour), bold and
 * inverse, CR/LF/CRLF, tab and edge wrapping; every other escape (OSC
 * hyperlinks, erase-line, cursor addressing) is consumed without effect so a
 * realistic prompt parses to the same grid the emulator draws.
 */
export function renderPromptToCells(input: string, cols = 80): TerminalPromptFrame {
  const width = Math.max(1, Math.min(400, Math.floor(cols)));
  const grid: TerminalPromptCell[][] = [[]];
  const pen: Pen = { foreground: null, background: null, bold: false, inverse: false };
  let x = 0;
  let y = 0;

  const ensureRow = (): TerminalPromptCell[] => {
    while (grid.length <= y) grid.push([]);
    return grid[y]!;
  };

  const newline = (): void => {
    x = 0;
    y += 1;
    ensureRow();
  };

  const put = (char: string): void => {
    const row = ensureRow();
    while (row.length < x) {
      row.push({ char: " ", foreground: null, background: null, bold: false, inverse: false });
    }
    row.push({
      char,
      foreground: pen.foreground,
      background: pen.background,
      bold: pen.bold,
      inverse: pen.inverse,
    });
    x += 1;
    if (x >= width) {
      x = 0;
      y += 1;
      ensureRow();
    }
  };

  let i = 0;
  while (i < input.length) {
    const char = input[i]!;
    if (char === "\u001b") {
      const next = input[i + 1];
      if (next === "[") {
        // oxlint-disable-next-line no-control-regex -- the fixture renderer consumes raw terminal output, so ESC matches literally here
        const match = /^\u001b\[([0-9;?]*)?([A-Za-z])/.exec(input.slice(i, i + 32));
        if (match) {
          const [, paramsText = "", final = ""] = match;
          if (final === "m") {
            const params =
              paramsText === "" ? [0] : paramsText.split(";").map((p) => (p === "" ? 0 : Number(p)));
            applySgr(
              pen,
              params.map((p) => (Number.isFinite(p) ? Math.trunc(p) : 0)),
            );
          } else if (final === "G") {
            // CHA: absolute column, 1-based. Prompts use it after \r for padding.
            const column = Number(paramsText) || 1;
            x = Math.max(0, Math.min(width - 1, column - 1));
          }
          i += match[0].length;
          continue;
        }
        i += 2;
        continue;
      }
      if (next === "]") {
        // OSC: consume through BEL or ST.
        const bel = input.indexOf("\u0007", i);
        const st = input.indexOf("\u001b\\", i);
        const end = bel === -1 ? st : st === -1 ? bel : Math.min(bel, st);
        i = end === -1 ? input.length : end + (end === bel ? 1 : 2);
        continue;
      }
      if (next === "(" || next === ")" || next === "#") {
        i += 3;
        continue;
      }
      i += 1;
      continue;
    }
    if (char === "\n") {
      newline();
      i += 1;
      continue;
    }
    if (char === "\r") {
      if (input[i + 1] === "\n") {
        newline();
        i += 2;
        continue;
      }
      x = 0;
      i += 1;
      continue;
    }
    if (char === "\b") {
      x = Math.max(0, x - 1);
      i += 1;
      continue;
    }
    if (char === "\t") {
      do {
        put(" ");
      } while (x % 8 !== 0);
      i += 1;
      continue;
    }
    const codepoint = input.codePointAt(i) ?? 0;
    put(String.fromCodePoint(codepoint));
    i += codepoint > 0xffff ? 2 : 1;
  }

  return { rows: grid, cursor: { x, y } };
}

/**
 * Effective cell colours after inverse video, against the terminal defaults.
 * A highlighted prompt block (SGR 7) swaps its colours exactly this way; the
 * garbled "~" block from the Duo report is what a missed swap looks like.
 */
export function resolvePromptCellColors(
  cell: TerminalPromptCell,
  defaults: { readonly foreground: TerminalCellRgb; readonly background: TerminalCellRgb },
): { readonly foreground: TerminalCellRgb; readonly background: TerminalCellRgb } {
  if (!cell.inverse) {
    return {
      foreground: cell.foreground ?? defaults.foreground,
      background: cell.background ?? defaults.background,
    };
  }
  return {
    foreground: cell.background ?? defaults.background,
    background: cell.foreground ?? defaults.foreground,
  };
}
