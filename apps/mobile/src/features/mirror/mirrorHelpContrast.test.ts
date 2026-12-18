/**
 * WCAG AA contrast pins for the Mirror chrome: fixed foreground/surface pairs in every theme
 * (the menu, round targets and help sheet are always dark), so a pair can never quietly become
 * theme-dependent, plus the still-themed fills. Small text clears 4.5:1 and icons 3:1.
 */

import { describe, expect, it } from "vite-plus/test";

import { MOBILE_THEME_IDS, themeColorContrastRatio } from "../../lib/mobileTheme";
import { getMobileThemeRuntimeVariables } from "../../lib/mobileThemeVariables";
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
    },
  );
});
