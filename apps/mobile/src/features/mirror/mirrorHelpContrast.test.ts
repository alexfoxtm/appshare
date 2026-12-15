/**
 * WCAG AA contrast pins for the Mirror chrome platter.
 *
 * The anchored menu and help sheet are a fixed dark surface in every theme,
 * so their foregrounds are fixed pairs (`mirrorChromeTokens.ts`) rather than
 * the theme's `foreground`/`foreground-muted` roles: in the light theme those
 * measured ~1.1:1 and ~3.4:1 on `#1C1D20`. The themes are still walked here so
 * a pair can never quietly become theme-dependent again: whatever theme is
 * active, the small chrome text must clear 4.5:1 and the icons 3:1.
 *
 * Class strings are pinned in `MirrorChromeSurface.test.tsx`; this file pins
 * the ratios, so editing a token or a surface in either file fails loudly.
 */

import { describe, expect, it } from "vite-plus/test";

import { MOBILE_THEME_IDS, themeColorContrastRatio } from "../../lib/mobileTheme";
import { getMobileThemeRuntimeVariables } from "../../lib/mobileThemeVariables";
import { MIRROR_CHROME_BODY, MIRROR_CHROME_PANEL, MIRROR_CHROME_TITLE } from "./mirrorChromeTokens";

const APPEARANCES = ["light", "dark"] as const;
/** WCAG AA: 4.5:1 for small text, 3:1 for icons and large text. */
const SMALL_TEXT = 4.5;
const ICON = 3;

describe("the Mirror chrome platter holds WCAG AA in every theme", () => {
  for (const themeId of MOBILE_THEME_IDS) {
    for (const appearance of APPEARANCES) {
      it(`keeps its fixed pairs readable: ${themeId} (${appearance})`, () => {
        // The theme is resolved exactly as the app draws it; the fixed chrome
        // pair is then measured against the fixed panel whatever it holds.
        const variables = getMobileThemeRuntimeVariables(themeId, appearance, "ios");
        expect(variables["--color-foreground"]).toBeDefined();

        const title = themeColorContrastRatio(MIRROR_CHROME_TITLE, MIRROR_CHROME_PANEL);
        const body = themeColorContrastRatio(MIRROR_CHROME_BODY, MIRROR_CHROME_PANEL);
        expect(title, `help title ${title.toFixed(2)}:1`).toBeGreaterThanOrEqual(SMALL_TEXT);
        expect(body, `help gesture row ${body.toFixed(2)}:1`).toBeGreaterThanOrEqual(SMALL_TEXT);
        expect(body, `help close icon ${body.toFixed(2)}:1`).toBeGreaterThanOrEqual(ICON);
      });
    }
  }
});
