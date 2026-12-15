/**
 * WCAG AA contrast pins for the Mirror chrome.
 *
 * The anchored menu, the round chrome targets and the help sheet are a fixed
 * dark surface in every theme, so their foregrounds are fixed pairs
 * (`mirrorChromeTokens.ts`) rather than the theme's foreground roles: in the
 * light theme those measured ~1.05:1 on the round button, ~1.14:1 on the menu
 * and ~3.4:1 for muted values. The themes are still walked here so a pair can
 * never quietly become theme-dependent again: whatever theme is active, the
 * small chrome text must clear 4.5:1 and the icons 3:1.
 *
 * The fills that stay themed (quality cards, Space chips, command keys) are
 * walked the same way, so their own themed labels stay readable too.
 *
 * Class strings are pinned in `MirrorChromeSurface.test.tsx` and the menu
 * pages in `MirrorOverflowMenu.ios.test.tsx`; this file pins the ratios, so
 * editing a token or a surface in either file fails loudly.
 */

import { describe, expect, it } from "vite-plus/test";

import { MOBILE_THEME_IDS, themeColorContrastRatio } from "../../lib/mobileTheme";
import { getMobileThemeRuntimeVariables } from "../../lib/mobileThemeVariables";
import {
  MIRROR_CHROME_BODY,
  MIRROR_CHROME_CHOICE,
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
  { what: "selected choice", fg: WHITE, bg: MIRROR_CHROME_CHOICE, min: SMALL_TEXT },
];

describe("the Mirror chrome holds WCAG AA in every theme", () => {
  for (const themeId of MOBILE_THEME_IDS) {
    for (const appearance of APPEARANCES) {
      it(`keeps its fixed pairs readable: ${themeId} (${appearance})`, () => {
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
          [
            "quality card",
            variables["--color-secondary-foreground"],
            variables["--color-secondary"],
          ],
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
          [
            "command key",
            variables["--color-secondary-foreground"],
            variables["--color-secondary"],
          ],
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
      });
    }
  }
});
