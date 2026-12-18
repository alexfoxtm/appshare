export const MOBILE_SHAPE = {
  group: { ios: 24, android: 28 },
  toast: 26,
  glass: 32,
} as const;

/**
 * The one leading column of a grouped list: a section heading, every row's text and readout, and
 * the footnote under it start here, never at a second inset. 16 pt is Tailwind's `px-4`, the
 * inset `ListRowLayout` already gives a row.
 */
export const MOBILE_LIST_TEXT_COLUMN = { inset: 16, className: "px-4" } as const;

export const MOBILE_MOTION = {
  adjust: 120,
  enter: 200,
  exit: 150,
} as const;

/**
 * Tabletop deck: the smallest display-options card, the narrowest side card, and the floating
 * popover's cap. The 128pt floor is the card head, 12pt content padding, one nominal 48pt row
 * and 12pt bottom padding; larger type scrolls inside the card. The 12pt deck gap matches
 * `MIRROR_DOCKED_TOP_PAD` numerically and stays local to the pure layout module.
 */
export const MOBILE_MIRROR_DECK = {
  panelMinHeight: 128,
  panelMinWidth: 280,
  panelMax: 360,
} as const;
