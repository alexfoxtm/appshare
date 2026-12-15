/**
 * The iPhone Duo edge rail's geometry in iOS points (Astra's Duo rail spec):
 * one flush right column shared by every Duo surface, so Home, Settings,
 * sheets, Mirror, Terminal and pairing cannot drift apart.
 */
export const DUO_RAIL_COLUMN_WIDTH = 56;
export const DUO_RAIL_BUTTON_SIZE = 44;
export const DUO_RAIL_TERMINAL_BUTTON_SIZE = 48;
export const DUO_RAIL_GAP = 4;
export const DUO_RAIL_DIVIDER_WIDTH = 24;
export const DUO_RAIL_DIVIDER_HEIGHT = 1;
export const DUO_RAIL_STATUS_PILL_HEIGHT = 32;
export const DUO_RAIL_TOP_CLEARANCE = 8;
export const DUO_RAIL_BOTTOM_CLEARANCE = 8;
export const DUO_RAIL_SHEET_TOP_CLEARANCE = 8;
export const DUO_RAIL_CORNER_RADIUS = 0;
export const DUO_RAIL_OUTER_MARGIN = 0;

/** Side clearance of a button in the 56 pt column: 6 standard, 4 Terminal. */
export function duoRailButtonClearance(buttonSize = DUO_RAIL_BUTTON_SIZE): number {
  return (DUO_RAIL_COLUMN_WIDTH - buttonSize) / 2;
}

/** The interactive column's left edge inside the flush panel. */
export function duoRailColumnX(width: number, safeRight: number): number {
  return Math.max(0, width - safeRight - DUO_RAIL_COLUMN_WIDTH);
}

/** The column's top: the status pill row, then the extra clearance. */
export function duoRailItemsTop(safeTop: number): number {
  return safeTop + DUO_RAIL_STATUS_PILL_HEIGHT + DUO_RAIL_TOP_CLEARANCE;
}

/** The column's bottom: the safe floor, or the IME's top, with clearance. */
export function duoRailItemsBottom(height: number, safeBottom: number, keyboardHeight = 0): number {
  return keyboardHeight > 0
    ? height - keyboardHeight - DUO_RAIL_BOTTOM_CLEARANCE
    : height - Math.max(safeBottom, DUO_RAIL_BOTTOM_CLEARANCE);
}
