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

// Keep the same border box on every edge to center the controls, but paint
// only the divider against the content. The outer edges meet the window.
export const DUO_RAIL_CLASS_NAME = "border border-transparent border-l-border bg-glass-surface";
const DUO_RAIL_BORDER_WIDTH = 1;

export function duoRailSurfaceStyle(insets: { top: number; right: number; bottom: number }) {
  return {
    position: "absolute",
    top: DUO_RAIL_OUTER_MARGIN,
    right: DUO_RAIL_OUTER_MARGIN,
    bottom: DUO_RAIL_OUTER_MARGIN,
    width: DUO_RAIL_COLUMN_WIDTH + insets.right,
    borderRadius: DUO_RAIL_CORNER_RADIUS,
    paddingTop: Math.max(0, insets.top - DUO_RAIL_BORDER_WIDTH),
    paddingBottom: Math.max(0, insets.bottom - DUO_RAIL_BORDER_WIDTH),
    paddingRight: insets.right,
  } as const;
}

/** The interactive column's left edge inside the flush panel. */
export function duoRailColumnX(width: number, safeRight: number): number {
  return Math.max(0, width - safeRight - DUO_RAIL_COLUMN_WIDTH);
}

/** The column's top: the status pill row, then the extra clearance. */
export function duoRailItemsTop(safeTop: number): number {
  return safeTop + DUO_RAIL_STATUS_PILL_HEIGHT + DUO_RAIL_TOP_CLEARANCE;
}

/** Only the controls move above the keyboard. The surface stays full height. */
export function duoRailBottomInset(safeBottom: number, keyboardHeight = 0): number {
  return Math.max(safeBottom, Math.max(0, keyboardHeight) + DUO_RAIL_BOTTOM_CLEARANCE);
}
