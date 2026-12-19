/**
 * WCAG AA contrast pins for the Mirror chrome: fixed foreground/surface pairs in every theme
 * (the iOS menu, round targets and help sheet are always dark), the same pairs on Android's
 * Material roles, and the wallpaper-derived Material You palette the Android chrome follows.
 * Small text clears 4.5:1 and icons 3:1.
 */

import { describe, expect, it } from "vite-plus/test";

import {
  DEFAULT_MOBILE_THEME_ID,
  MOBILE_THEME_IDS,
  themeColorContrastRatio,
} from "../../lib/mobileTheme";
import { getMobileThemeRuntimeVariables } from "../../lib/mobileThemeVariables";
import { materialYouPaletteToMobileThemeVariables } from "../../lib/materialYouTheme.android";
import type { MaterialYouPalette } from "../../lib/materialYouPalette";
import type { MobileThemeVariables } from "../../lib/mobileTheme";
import {
  MIRROR_CHROME_BODY,
  MIRROR_CHROME_CHOICE_OVERLAY,
  MIRROR_CHROME_DANGER,
  MIRROR_CHROME_KEY_ROW,
  MIRROR_CHROME_MENU,
  MIRROR_CHROME_PANEL,
  MIRROR_CHROME_ROUND,
  MIRROR_CHROME_SELECTED_ROW,
  MIRROR_CHROME_TITLE,
} from "./mirrorChromeTokens";

const APPEARANCES = ["light", "dark"] as const;
const platform = process.env.T3_MOBILE_TEST_PLATFORM === "android" ? "android" : "ios";
/** WCAG AA: 4.5:1 for small text, 3:1 for icons and large text. */
const SMALL_TEXT = 4.5;
const ICON = 3;

/** The black stage and the display chip's avatar, both fixed dark surfaces. */
const STAGE_BLACK = "#000000";
const DISPLAY_AVATAR = "#282A2E";
const WHITE = "#FFFFFF";

/** Every fixed foreground the Mirror chrome draws and the surface under it. */
const FIXED_PAIRS: ReadonlyArray<{
  readonly what: string;
  readonly fg: string;
  readonly bg: string;
  readonly min: number;
}> = [
  { what: "help title", fg: MIRROR_CHROME_TITLE, bg: MIRROR_CHROME_PANEL, min: SMALL_TEXT },
  { what: "help rows", fg: MIRROR_CHROME_BODY, bg: MIRROR_CHROME_PANEL, min: SMALL_TEXT },
  { what: "menu title", fg: MIRROR_CHROME_TITLE, bg: MIRROR_CHROME_MENU, min: SMALL_TEXT },
  {
    what: "menu labels and values",
    fg: MIRROR_CHROME_BODY,
    bg: MIRROR_CHROME_MENU,
    min: SMALL_TEXT,
  },
  {
    what: "menu destructive note",
    fg: MIRROR_CHROME_DANGER,
    bg: MIRROR_CHROME_MENU,
    min: SMALL_TEXT,
  },
  {
    what: "help destructive note",
    fg: MIRROR_CHROME_DANGER,
    bg: MIRROR_CHROME_PANEL,
    min: SMALL_TEXT,
  },
  { what: "round button glyph", fg: MIRROR_CHROME_BODY, bg: MIRROR_CHROME_ROUND, min: ICON },
  { what: "round button title", fg: MIRROR_CHROME_TITLE, bg: MIRROR_CHROME_ROUND, min: ICON },
  { what: "display name", fg: MIRROR_CHROME_TITLE, bg: STAGE_BLACK, min: SMALL_TEXT },
  { what: "inactive guidance", fg: MIRROR_CHROME_BODY, bg: STAGE_BLACK, min: SMALL_TEXT },
  { what: "key strip glyph", fg: MIRROR_CHROME_BODY, bg: MIRROR_CHROME_KEY_ROW, min: ICON },
  {
    what: "selected row title",
    fg: MIRROR_CHROME_TITLE,
    bg: MIRROR_CHROME_SELECTED_ROW,
    min: SMALL_TEXT,
  },
  { what: "selected row check", fg: MIRROR_CHROME_BODY, bg: MIRROR_CHROME_SELECTED_ROW, min: ICON },
  { what: "display avatar glyph", fg: MIRROR_CHROME_BODY, bg: DISPLAY_AVATAR, min: ICON },
  { what: "selected choice", fg: WHITE, bg: MIRROR_CHROME_CHOICE_OVERLAY, min: SMALL_TEXT },
];

/**
 * The Android chrome's Material roles (MirrorChromeSurface): the muted disabled
 * icon, the destructive icon on the bar and on its error container, the titles
 * and body, the active fill and the selected row/segment.
 */
const ANDROID_PAIRS: ReadonlyArray<{
  readonly what: string;
  readonly fg: keyof MobileThemeVariables;
  readonly bg: keyof MobileThemeVariables;
  readonly min: number;
}> = [
  {
    what: "disabled icon",
    fg: "--color-foreground-muted",
    bg: "--color-card",
    min: ICON,
  },
  {
    what: "destructive icon on the bar",
    fg: "--color-danger-foreground",
    bg: "--color-card",
    min: ICON,
  },
  {
    what: "destructive icon on its target",
    fg: "--color-danger-foreground",
    bg: "--color-danger",
    min: ICON,
  },
  { what: "chrome title", fg: "--color-foreground", bg: "--color-card", min: SMALL_TEXT },
  { what: "chrome body", fg: "--color-foreground-muted", bg: "--color-card", min: SMALL_TEXT },
  {
    what: "active toggle glyph",
    fg: "--color-primary-foreground",
    bg: "--color-primary",
    min: ICON,
  },
  {
    what: "selected row title",
    fg: "--color-foreground",
    bg: "--color-secondary",
    min: SMALL_TEXT,
  },
  {
    what: "selected segment label",
    fg: "--color-secondary-foreground",
    bg: "--color-secondary",
    min: SMALL_TEXT,
  },
];

function expectAndroidPairs(variables: MobileThemeVariables, where: string): void {
  for (const pair of ANDROID_PAIRS) {
    const fg = variables[pair.fg];
    const bg = variables[pair.bg];
    expect(fg, `${pair.what}: ${pair.fg} ${where}`).toBeDefined();
    expect(bg, `${pair.what}: ${pair.bg} ${where}`).toBeDefined();
    const ratio = themeColorContrastRatio(fg, bg);
    expect(ratio, `${pair.what} ${ratio.toFixed(2)}:1 ${where}`).toBeGreaterThanOrEqual(pair.min);
  }
}

/** The Material 3 baseline scheme, the palette a wallpaper seeds before it tints it. */
const MATERIAL_YOU_BASELINE: Readonly<Record<(typeof APPEARANCES)[number], MaterialYouPalette>> = {
  light: {
    primary: "#6750A4",
    onPrimary: "#FFFFFF",
    primaryContainer: "#EADDFF",
    onPrimaryContainer: "#21005D",
    inversePrimary: "#D0BCFF",
    secondaryContainer: "#E8DEF8",
    onSecondaryContainer: "#1D192B",
    tertiary: "#7D5260",
    tertiaryContainer: "#FFD8E4",
    onTertiaryContainer: "#31111D",
    surface: "#FEF7FF",
    onSurface: "#1D1B20",
    onSurfaceVariant: "#49454F",
    surfaceContainer: "#F3EDF7",
    surfaceContainerHigh: "#ECE6F0",
    surfaceContainerHighest: "#E6E0E9",
    surfaceContainerLow: "#F7F2FA",
    surfaceContainerLowest: "#FFFFFF",
    errorContainer: "#F9DEDC",
    onErrorContainer: "#410E0B",
    outline: "#79747E",
    outlineVariant: "#CAC4D0",
    scrim: "#000000",
  },
  dark: {
    primary: "#D0BCFF",
    onPrimary: "#381E72",
    primaryContainer: "#4F378B",
    onPrimaryContainer: "#EADDFF",
    inversePrimary: "#6750A4",
    secondaryContainer: "#4A4458",
    onSecondaryContainer: "#E8DEF8",
    tertiary: "#EFB8C8",
    tertiaryContainer: "#633B48",
    onTertiaryContainer: "#FFD8E4",
    surface: "#141218",
    onSurface: "#E6E0E9",
    onSurfaceVariant: "#CAC4D0",
    surfaceContainer: "#211F26",
    surfaceContainerHigh: "#2B2930",
    surfaceContainerHighest: "#36343B",
    surfaceContainerLow: "#1D1B20",
    surfaceContainerLowest: "#0F0D13",
    errorContainer: "#8C1D18",
    onErrorContainer: "#F9DEDC",
    outline: "#938F99",
    outlineVariant: "#49454F",
    scrim: "#000000",
  },
};

const THEME_CASES = MOBILE_THEME_IDS.flatMap((themeId) =>
  APPEARANCES.map((appearance) => ({ themeId, appearance })),
);

describe("the Mirror chrome holds WCAG AA in every theme", () => {
  it.each(THEME_CASES)(
    "keeps its fixed pairs readable: $themeId ($appearance)",
    ({ themeId, appearance }) => {
      // The theme is resolved exactly as the app draws it; the fixed pair is
      // then measured against the fixed surface whatever it holds.
      const variables = getMobileThemeRuntimeVariables(themeId, appearance, platform);
      expect(variables["--color-foreground"]).toBeDefined();

      for (const pair of FIXED_PAIRS) {
        const ratio = themeColorContrastRatio(pair.fg, pair.bg);
        expect(ratio, `${pair.what} ${ratio.toFixed(2)}:1`).toBeGreaterThanOrEqual(pair.min);
      }

      // The fills that stay themed keep their own themed labels: quality
      // cards, Space chips and command keys must read in both appearances.
      const themedPairs = [
        ["quality card", variables["--color-secondary-foreground"], variables["--color-secondary"]],
        [
          "quality card selected",
          variables["--color-primary-foreground"],
          variables["--color-primary"],
        ],
        ["space chip", variables["--color-secondary-foreground"], variables["--color-secondary"]],
        [
          "space chip selected",
          variables["--color-primary-foreground"],
          variables["--color-primary"],
        ],
        ["command key", variables["--color-secondary-foreground"], variables["--color-secondary"]],
        [
          "command key selected",
          variables["--color-primary-foreground"],
          variables["--color-primary"],
        ],
      ] as const;
      for (const [what, fg, bg] of themedPairs) {
        const ratio = themeColorContrastRatio(fg, bg);
        expect(ratio, `${what} ${ratio.toFixed(2)}:1`).toBeGreaterThanOrEqual(SMALL_TEXT);
      }

      // The Android chrome follows these roles, so hold them to the same bar.
      expectAndroidPairs(variables, `${themeId} (${appearance})`);
    },
  );

  it.each(APPEARANCES)(
    "keeps the Android chrome readable on a wallpaper-derived palette (%s)",
    (appearance) => {
      // The real Material You mapping, not the default scheme the theme id
      // falls back to without a device palette.
      const base = getMobileThemeRuntimeVariables(DEFAULT_MOBILE_THEME_ID, appearance, "android");
      const variables = materialYouPaletteToMobileThemeVariables(
        MATERIAL_YOU_BASELINE[appearance],
        appearance,
        base,
      );
      expectAndroidPairs(variables, `material-you (${appearance})`);
    },
  );
});
