/**
 * The theme runtime decides when to re-apply the native color scheme and which
 * Uniwind theme names receive text variables. These rows pin both halves: a font
 * change must not fight the system scheme, and no theme may miss its variables.
 */

import { describe, expect, it, vi } from "vite-plus/test";

import { BUILT_IN_THEME_IDS } from "@t3tools/shared/themePalettes";

import { resolveTextScaleVariables } from "./appearancePreferences";
import { resolveFontFamilyVariables } from "./fontFamilies";
import {
  DEFAULT_MOBILE_THEME_ID,
  type MobileThemeAppearance,
  type MobileThemeId,
} from "./mobileTheme";
import {
  createMobileThemeRuntimeOperations,
  getMobileUniwindThemeName,
  type MobileThemeRuntimeOperation,
  type MobileThemeRuntimeState,
  type MobileUniwindThemeName,
} from "./mobileThemeRuntime";

// fontFamilies reads Platform at module load; the runtime operations never use it.
vi.mock("react-native", () => ({ Platform: { OS: "ios" } }));

const BASE_STATE: MobileThemeRuntimeState = {
  baseFontSize: 16,
  fontId: "system",
  monoFontId: "system",
  themeAppearance: "light",
  themeMode: "system",
};

const UNIWIND_THEME_NAMES: ReadonlyArray<MobileUniwindThemeName> = [
  "light",
  "dark",
  ...BUILT_IN_THEME_IDS.flatMap((themeId) => [`${themeId}-light`, `${themeId}-dark`] as const),
];

function textVariables(state: MobileThemeRuntimeState): Record<string, string | number> {
  return {
    ...resolveTextScaleVariables(state.baseFontSize),
    ...resolveFontFamilyVariables(state.fontId, state.monoFontId),
  };
}

function textOperations(state: MobileThemeRuntimeState): MobileThemeRuntimeOperation[] {
  const variables = textVariables(state);
  return UNIWIND_THEME_NAMES.map((themeName): MobileThemeRuntimeOperation => ({
    kind: "update-text-variables",
    themeName,
    variables,
  }));
}

function appearanceOperation(state: MobileThemeRuntimeState): MobileThemeRuntimeOperation {
  return {
    kind: "set-appearance-mode",
    appearance: state.themeAppearance,
    themeMode: state.themeMode,
  };
}

describe("getMobileUniwindThemeName", () => {
  interface ThemeNameCase {
    readonly name: string;
    readonly themeId: MobileThemeId;
    readonly appearance: MobileThemeAppearance;
    readonly expected: MobileUniwindThemeName;
  }

  const cases: ReadonlyArray<ThemeNameCase> = [
    {
      name: "the default theme in light",
      themeId: DEFAULT_MOBILE_THEME_ID,
      appearance: "light",
      expected: "light",
    },
    {
      name: "the default theme in dark",
      themeId: DEFAULT_MOBILE_THEME_ID,
      appearance: "dark",
      expected: "dark",
    },
    {
      name: "Material You in light",
      themeId: "material-you",
      appearance: "light",
      expected: "light",
    },
    { name: "Material You in dark", themeId: "material-you", appearance: "dark", expected: "dark" },
    ...BUILT_IN_THEME_IDS.flatMap((themeId): ThemeNameCase[] => [
      { name: `${themeId} in light`, themeId, appearance: "light", expected: `${themeId}-light` },
      { name: `${themeId} in dark`, themeId, appearance: "dark", expected: `${themeId}-dark` },
    ]),
  ];

  it.each(cases)("$name", ({ themeId, appearance, expected }) => {
    expect(getMobileUniwindThemeName(themeId, appearance)).toBe(expected);
  });
});

describe("createMobileThemeRuntimeOperations", () => {
  interface OperationCase {
    readonly name: string;
    readonly previous: MobileThemeRuntimeState;
    readonly next: MobileThemeRuntimeState;
  }

  const firstRunCases: ReadonlyArray<{
    readonly name: string;
    readonly state: MobileThemeRuntimeState;
  }> = [
    { name: "the default state", state: BASE_STATE },
    {
      name: "a dark system state with other fonts",
      state: {
        baseFontSize: 18,
        fontId: "dm-sans",
        monoFontId: "meslo",
        themeAppearance: "dark",
        themeMode: "system",
      },
    },
    {
      name: "a forced light state",
      state: { ...BASE_STATE, themeAppearance: "light", themeMode: "light" },
    },
  ];

  it.each(firstRunCases)(
    "applies the appearance and every theme's text variables on the first run: $name",
    ({ state }) => {
      expect(createMobileThemeRuntimeOperations(null, state)).toEqual([
        ...textOperations(state),
        appearanceOperation(state),
      ]);
    },
  );

  const themeModeCases: ReadonlyArray<OperationCase> = [
    {
      name: "system to light",
      previous: { ...BASE_STATE, themeMode: "system" },
      next: { ...BASE_STATE, themeMode: "light" },
    },
    {
      name: "light to dark",
      previous: { ...BASE_STATE, themeMode: "light" },
      next: { ...BASE_STATE, themeMode: "dark" },
    },
  ];

  it.each(themeModeCases)("re-applies the appearance mode only: $name", ({ previous, next }) => {
    expect(createMobileThemeRuntimeOperations(previous, next)).toEqual([appearanceOperation(next)]);
  });

  const textOnlyCases: ReadonlyArray<OperationCase> = [
    { name: "base font size", previous: BASE_STATE, next: { ...BASE_STATE, baseFontSize: 18 } },
    { name: "sans font", previous: BASE_STATE, next: { ...BASE_STATE, fontId: "dm-sans" } },
    { name: "mono font", previous: BASE_STATE, next: { ...BASE_STATE, monoFontId: "meslo" } },
  ];

  it.each(textOnlyCases)("updates the text variables only: $name", ({ previous, next }) => {
    expect(createMobileThemeRuntimeOperations(previous, next)).toEqual(textOperations(next));
  });

  it("does nothing when only the appearance changes", () => {
    const previous: MobileThemeRuntimeState = { ...BASE_STATE, themeAppearance: "dark" };
    const next: MobileThemeRuntimeState = { ...BASE_STATE, themeAppearance: "light" };

    expect(createMobileThemeRuntimeOperations(previous, next)).toEqual([]);
  });

  it("does nothing for an identical state", () => {
    expect(createMobileThemeRuntimeOperations(BASE_STATE, { ...BASE_STATE })).toEqual([]);
  });
});
