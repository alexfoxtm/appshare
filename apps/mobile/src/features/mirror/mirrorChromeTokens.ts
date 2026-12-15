/**
 * The fixed foreground/background pairs of the Mirror chrome panels.
 *
 * The anchored menu and the help sheet are always a dark platter, whatever
 * the app theme is. Their text therefore cannot ride the theme's
 * `foreground`/`foreground-muted` roles: the light theme's near-black values
 * measure ~1.1:1 and ~3.4:1 on the panel. These pairs are fixed instead, and
 * `mirrorHelpContrast.test.ts` holds each one to WCAG AA in every theme.
 */

/** The anchored panel's fill (`bg-[#1C1D20]`). */
export const MIRROR_CHROME_PANEL = "#1C1D20";
/** Titles, headers and primary labels on the panel. */
export const MIRROR_CHROME_TITLE = "#F5F5F5";
/** Gesture rows, values and secondary icons on the panel. */
export const MIRROR_CHROME_BODY = "#BFC1C7";
