/**
 * The fixed foreground/background pairs of the Mirror chrome panels.
 *
 * The anchored menu and the help sheet are always a dark platter, whatever
 * the app theme is. Their text therefore cannot ride the theme's
 * `foreground`/`foreground-muted` roles: the light theme's near-black values
 * measure ~1.1:1 and ~3.4:1 on the panel. These pairs are fixed instead, and
 * `mirrorHelpContrast.test.ts` holds each one to WCAG AA in every theme.
 */

/** The anchored help sheet's fill (`bg-[#1C1D20]`). */
export const MIRROR_CHROME_PANEL = "#1C1D20";
/** The overflow menu's fill (`bg-[#1C1C1E]`). */
export const MIRROR_CHROME_MENU = "#1C1C1E";
/** The tonal round chrome button (`bg-[#222326]`). */
export const MIRROR_CHROME_ROUND = "#222326";
/** The key accessory strip (`bg-[#141517]`). */
export const MIRROR_CHROME_KEY_ROW = "#141517";
/** The selected menu row's tonal fill (`bg-[#232B3D]`). */
export const MIRROR_CHROME_SELECTED_ROW = "#232B3D";
/**
 * The selected choice pill. The iOS blue (`#0A84FF`) holds white 13 pt labels
 * at only 3.65:1, so the small-text pill is darker (5.65:1) on both platforms.
 */
export const MIRROR_CHROME_CHOICE = "#0064CE";
/** Titles, headers and primary labels on the fixed surfaces. */
export const MIRROR_CHROME_TITLE = "#F5F5F5";
/** Rows, values, captions and secondary icons on the fixed surfaces. */
export const MIRROR_CHROME_BODY = "#BFC1C7";
/** Destructive text and icons on the fixed surfaces: the light theme's red is 2.65:1 there. */
export const MIRROR_CHROME_DANGER = "#FF8A8D";
