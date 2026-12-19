import { describe, expect, it } from "vite-plus/test";

import {
  normalizeBaseFontSize,
  resolveAppearance,
  resolveAppearancePreferences,
  resolveComposerTextRole,
  resolveMarkdownFontSizes,
  resolveMobileCodeSurface,
  resolveNativeMarkdownTypography,
  resolveScaledTextRole,
  resolveTextScaleVariables,
  scaledTypographyLineHeight,
  stepTerminalFontSize,
  type AppearancePreferences,
  type ResolvedAppearance,
  type ResolvedMarkdownFontSizes,
  type ResolvedMobileCodeSurface,
} from "./appearancePreferences";

type StoredAppearancePreferences = Parameters<typeof resolveAppearancePreferences>[0];

describe("normalizeBaseFontSize", () => {
  const table: ReadonlyArray<readonly [number | null | undefined, number]> = [
    [undefined, 16],
    [null, 16],
    [Number.NaN, 16],
    [Number.POSITIVE_INFINITY, 16],
    [10, 11],
    [10.4, 11],
    [10.6, 11],
    [15.4, 15],
    [15.5, 16],
    [21.6, 22],
    [23, 22],
  ];

  it.each(table)("normalizes %s to %s", (value, expected) => {
    expect(normalizeBaseFontSize(value)).toBe(expected);
  });
});

describe("resolveAppearancePreferences", () => {
  const defaults: AppearancePreferences = {
    baseFontSize: 16,
    terminalFontSize: null,
    codeFontSize: null,
    codeWordBreak: false,
  };

  const table: ReadonlyArray<readonly [StoredAppearancePreferences, AppearancePreferences]> = [
    [undefined, defaults],
    // The legacy field still sets the base size when the new one is absent.
    [{ markdownFontSize: 12 }, { ...defaults, baseFontSize: 12 }],
    [
      { baseFontSize: 12, markdownFontSize: 20 },
      { ...defaults, baseFontSize: 12 },
    ],
    [
      { baseFontSize: null, markdownFontSize: 20 },
      { ...defaults, baseFontSize: 20 },
    ],
    [{ terminalFontSize: 20 }, { ...defaults, terminalFontSize: 14 }],
    [{ terminalFontSize: 5 }, { ...defaults, terminalFontSize: 6 }],
    [{ terminalFontSize: Number.NaN }, defaults],
    [{ codeFontSize: 7 }, { ...defaults, codeFontSize: 8 }],
    [{ codeFontSize: 19 }, { ...defaults, codeFontSize: 18 }],
    [{ codeFontSize: 12.6 }, { ...defaults, codeFontSize: 13 }],
    [{ codeWordBreak: true }, { ...defaults, codeWordBreak: true }],
    [{ codeWordBreak: null }, defaults],
  ];

  it.each(table)("resolves %s", (stored, expected) => {
    expect(resolveAppearancePreferences(stored)).toEqual(expected);
  });
});

describe("resolveAppearance", () => {
  const preferences = (overrides: Partial<AppearancePreferences>): AppearancePreferences => ({
    baseFontSize: 16,
    terminalFontSize: null,
    codeFontSize: null,
    codeWordBreak: false,
    ...overrides,
  });

  const table: ReadonlyArray<readonly [AppearancePreferences, ResolvedAppearance]> = [
    [
      preferences({}),
      {
        baseFontSize: 16,
        terminalFontSize: 10.5,
        codeFontSize: 12,
        codeWordBreak: false,
        isTerminalFontSizeCustom: false,
        isCodeFontSizeCustom: false,
      },
    ],
    [
      preferences({ baseFontSize: 20 }),
      {
        baseFontSize: 20,
        terminalFontSize: 13,
        codeFontSize: 15,
        codeWordBreak: false,
        isTerminalFontSizeCustom: false,
        isCodeFontSizeCustom: false,
      },
    ],
    [
      preferences({ baseFontSize: 11 }),
      {
        baseFontSize: 11,
        terminalFontSize: 7,
        codeFontSize: 8,
        codeWordBreak: false,
        isTerminalFontSizeCustom: false,
        isCodeFontSizeCustom: false,
      },
    ],
    [
      preferences({ baseFontSize: 22 }),
      {
        baseFontSize: 22,
        terminalFontSize: 14,
        codeFontSize: 17,
        codeWordBreak: false,
        isTerminalFontSizeCustom: false,
        isCodeFontSizeCustom: false,
      },
    ],
    [
      preferences({ terminalFontSize: 12, codeFontSize: 10, codeWordBreak: true }),
      {
        baseFontSize: 16,
        terminalFontSize: 12,
        codeFontSize: 10,
        codeWordBreak: true,
        isTerminalFontSizeCustom: true,
        isCodeFontSizeCustom: true,
      },
    ],
  ];

  it.each(table)("resolves %j", (input, expected) => {
    expect(resolveAppearance(input)).toEqual(expected);
  });
});

describe("resolveMobileCodeSurface", () => {
  const table: ReadonlyArray<readonly [number, ResolvedMobileCodeSurface]> = [
    [
      12,
      {
        fontSize: 12,
        lineNumberFontSize: 11,
        rowHeight: 22,
        gutterWidth: 46,
        codePadding: 7,
        textVerticalInset: 2,
      },
    ],
    [
      8,
      {
        fontSize: 8,
        lineNumberFontSize: 8,
        rowHeight: 15,
        gutterWidth: 46,
        codePadding: 7,
        textVerticalInset: 2,
      },
    ],
    [
      18,
      {
        fontSize: 18,
        lineNumberFontSize: 17,
        rowHeight: 33,
        gutterWidth: 46,
        codePadding: 7,
        textVerticalInset: 2,
      },
    ],
    [
      30,
      {
        fontSize: 18,
        lineNumberFontSize: 17,
        rowHeight: 33,
        gutterWidth: 46,
        codePadding: 7,
        textVerticalInset: 2,
      },
    ],
    [
      5,
      {
        fontSize: 8,
        lineNumberFontSize: 8,
        rowHeight: 15,
        gutterWidth: 46,
        codePadding: 7,
        textVerticalInset: 2,
      },
    ],
  ];

  it.each(table)("resolves code font size %s", (codeFontSize, expected) => {
    expect(resolveMobileCodeSurface(codeFontSize)).toEqual(expected);
  });
});

describe("resolveMarkdownFontSizes", () => {
  const table: ReadonlyArray<readonly [number, ResolvedMarkdownFontSizes]> = [
    [
      16,
      {
        s: 14,
        m: 16,
        h1: 21,
        h2: 19,
        h3: 17,
        h4: 15,
        h5: 15,
        h6: 15,
        bodyLineHeight: 23,
        codeBlockFontSize: 13,
        codeBlockLineHeight: 19,
      },
    ],
    [
      11,
      {
        s: 10,
        m: 11,
        h1: 16,
        h2: 14,
        h3: 13,
        h4: 12,
        h5: 12,
        h6: 12,
        bodyLineHeight: 18,
        codeBlockFontSize: 10,
        codeBlockLineHeight: 16,
      },
    ],
    [
      22,
      {
        s: 19,
        m: 22,
        h1: 29,
        h2: 26,
        h3: 23,
        h4: 21,
        h5: 21,
        h6: 21,
        bodyLineHeight: 32,
        codeBlockFontSize: 18,
        codeBlockLineHeight: 24,
      },
    ],
  ];

  it.each(table)("resolves markdown sizes for base %s", (baseFontSize, expected) => {
    expect(resolveMarkdownFontSizes(baseFontSize)).toEqual(expected);
  });
});

describe("resolveTextScaleVariables", () => {
  it("pins every role and line height at the default size", () => {
    expect(resolveTextScaleVariables(16)).toEqual({
      "--text-3xs": 11,
      "--text-3xs--line-height": 14,
      "--text-2xs": 12,
      "--text-2xs--line-height": 16,
      "--text-xs": 13,
      "--text-xs--line-height": 17,
      "--text-sm": 14,
      "--text-sm--line-height": 19,
      "--text-base": 16,
      "--text-base--line-height": 23,
      "--text-lg": 18,
      "--text-lg--line-height": 23,
      "--text-xl": 21,
      "--text-xl--line-height": 28,
      "--text-2xl": 26,
      "--text-2xl--line-height": 32,
      "--text-3xl": 30,
      "--text-3xl--line-height": 36,
    });
  });
});

describe("scaledTypographyLineHeight", () => {
  const table: ReadonlyArray<readonly [{ readonly lineHeight: number }, number, number]> = [
    [{ lineHeight: 23 }, 11, 16],
    [{ lineHeight: 23 }, 22, 32],
    [{ lineHeight: 14 }, 11, 10],
  ];

  it.each(table)("scales line height %j at base %s to %s", (role, baseFontSize, expected) => {
    expect(scaledTypographyLineHeight(role, baseFontSize)).toBe(expected);
  });
});

describe("resolveScaledTextRole", () => {
  const table = [
    ["body", 22, { fontSize: 22, lineHeight: 32 }],
    ["micro", 11, { fontSize: 8, lineHeight: 10 }],
  ] as const;

  it.each(table)("scales %s at base %s", (role, baseFontSize, expected) => {
    expect(resolveScaledTextRole(role, baseFontSize)).toEqual(expected);
  });
});

describe("resolveComposerTextRole", () => {
  const table = [
    [{ fontSize: 16, lineHeight: 23 }, 1.5, "ios", { fontSize: 24, lineHeight: 34.5 }],
    [{ fontSize: 16, lineHeight: 23 }, 1, "ios", { fontSize: 16, lineHeight: 23 }],
  ] as const;

  it.each(table)("scales %j at %s on %s", (role, fontScale, os, expected) => {
    expect(resolveComposerTextRole(role, fontScale, os)).toEqual(expected);
  });

  it("leaves the role untouched on Android, which already sizes in sp", () => {
    const role = { fontSize: 16, lineHeight: 23 };
    expect(resolveComposerTextRole(role, 1.5, "android")).toBe(role);
  });
});

describe("resolveNativeMarkdownTypography", () => {
  it("derives the native markdown metrics from the base size", () => {
    expect(resolveNativeMarkdownTypography(16)).toEqual({
      fontSize: 16,
      lineHeight: 23,
      headingFontSizes: [21, 19, 17, 15, 15, 15],
    });
  });
});

describe("stepTerminalFontSize", () => {
  const table: ReadonlyArray<readonly [number, -1 | 1, number]> = [
    [10.5, 1, 11],
    [10.5, -1, 10],
    [14, 1, 14],
    [6, -1, 6],
    [13.9, 1, 14],
  ];

  it.each(table)("steps %s by %s to %s", (current, direction, expected) => {
    expect(stepTerminalFontSize(current, direction)).toBe(expected);
  });
});
