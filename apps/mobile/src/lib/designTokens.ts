export const MOBILE_SHAPE = {
  group: { ios: 24, android: 28 },
  toast: 26,
  glass: 32,
} as const;

const LIST_TEXT_INSET = 16;
const LIST_ICON_SIZE = 24;
const LIST_ICON_GAP = 12;

/**
 * The one leading column of a grouped list: a section heading, every row's text and readout, and
 * the footnote under it start here, never at a second inset. A row keeps the 24 pt icon slot and
 * its 12 pt gap whether or not it draws an icon, so the text rail is the same for every row.
 */
export const MOBILE_LIST_TEXT_COLUMN = {
  inset: LIST_TEXT_INSET,
  icon: LIST_ICON_SIZE,
  gap: LIST_ICON_GAP,
  rail: LIST_TEXT_INSET + LIST_ICON_SIZE + LIST_ICON_GAP,
  style: {
    paddingLeft: LIST_TEXT_INSET + LIST_ICON_SIZE + LIST_ICON_GAP,
    paddingRight: LIST_TEXT_INSET,
  },
} as const;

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
