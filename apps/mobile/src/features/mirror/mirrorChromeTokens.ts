/**
 * The fixed foreground/background pairs of the Mirror chrome panels. The round targets and the
 * help sheet are always a dark platter, whatever the app theme: the light theme's near-black
 * `foreground` values measure ~1.1:1 and ~3.4:1 on it. These pairs are fixed, and
 * `mirrorHelpContrast.test.ts` holds each to WCAG AA in every theme.
 */

/** The anchored help sheet's fill (`bg-[#1C1D20]`). */
export const MIRROR_CHROME_PANEL = "#1C1D20";
/** The tonal round chrome button (`bg-[#222326]`). */
export const MIRROR_CHROME_ROUND = "#222326";
/** The key accessory strip (`bg-[#141517]`). */
export const MIRROR_CHROME_KEY_ROW = "#141517";
/** Titles, headers and primary labels on the fixed surfaces. */
export const MIRROR_CHROME_TITLE = "#F5F5F5";
/** Rows, values, captions and secondary icons on the fixed surfaces. */
export const MIRROR_CHROME_BODY = "#BFC1C7";
/** Destructive text and icons on the fixed surfaces: the light theme's red is 2.65:1 there. */
export const MIRROR_CHROME_DANGER = "#FF8A8D";
