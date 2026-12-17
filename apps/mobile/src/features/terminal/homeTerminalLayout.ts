import type { Hinge } from "../../native/AndroidHingeObserver";

/** A rectangle in dp: window coordinates unless a caller says otherwise. */
export interface TerminalRect {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/**
 * One terminal cell row before the renderer reports its real cell: 1.35 em,
 * which stops being safe at a large Android font scale. The native grids
 * derive the real height from their font, so `terminalRowHeight` prefers the
 * measured cell the ready grid sends.
 */
export function terminalLineHeight(fontSize: number): number {
  return Math.ceil(fontSize * 1.35);
}

/**
 * The row height the budget spends: the renderer's reported cell (dp, points
 * on iOS - font scale and density included), else the 1.35 em estimate. At
 * 10.5 sp with font scale 1.5 on a 2x display the real Android cell is 22.5 dp.
 */
export function terminalRowHeight(fontSize: number, nativeCellHeight?: number | null): number {
  if (nativeCellHeight !== undefined && nativeCellHeight !== null && nativeCellHeight > 0) {
    return nativeCellHeight;
  }
  return terminalLineHeight(fontSize);
}

/**
 * The Android terminal canvas keeps 8 dp clear on every edge of its own bounds
 * (`TerminalCanvasView.contentPadding`). A budget that ignores the vertical
 * half counts cells the native view clips away; the iOS viewport draws flush,
 * so a caller passes the platform's real figure.
 */
export const TERMINAL_NATIVE_EDGE_INSET = 8;

/**
 * Rows a native Terminal grid never goes below. iOS admits a fit only at
 * `HomeTerminalLimits.minRows` and Android coerces its measured rows to the
 * same floor, so a budget of one row is a grid neither renderer can show.
 */
export const TERMINAL_MINIMUM_ROWS = 2;

/**
 * The Galaxy shell reuses T3 Mobile's Terminal chrome: a rounded black
 * viewport inset in the app chrome with a 56 dp bottom bar. The edge inset is
 * the chrome column beside the viewport; the corner radius is the black ring
 * drawn outside the native grid, so the rounding never covers a cell.
 */
export const TERMINAL_SHELL_EDGE_INSET = 12;
export const TERMINAL_SHELL_CORNER_RADIUS = 8;
export const TERMINAL_SHELL_BOTTOM_BAR_HEIGHT = 56;

/** The vertical band the shell's viewport rounding takes from the grid. */
export const TERMINAL_SHELL_VERTICAL_INSET = TERMINAL_SHELL_CORNER_RADIUS * 2;

export interface TerminalChromePlan {
  /** The header keeps its controls but gives up its spare vertical band. */
  readonly compactHeader: boolean;
  /** The key accessory row is reserved. */
  readonly accessory: boolean;
  /** The native grid's minimum complete rows still fit below the chrome. */
  readonly minimumRowsFit: boolean;
}

/**
 * Chooses what the Terminal chrome may keep in a window of this height. The
 * native grid floor is spent before the accessory: `nativeInset` is the
 * vertical band the native surface clips inside its own bounds, so a remainder
 * that only looks like rows never keeps the key row.
 */
export function planTerminalChrome(input: {
  readonly height: number;
  readonly headerFull: number;
  readonly headerCompact: number;
  readonly keyboard: number;
  readonly bottomInset: number;
  readonly accessory: number;
  readonly lineHeight: number;
  readonly minimumRows?: number;
  readonly nativeInset?: number;
}): TerminalChromePlan {
  const nativeInset = Math.max(0, input.nativeInset ?? 0);
  const minimumRows = Math.max(1, input.minimumRows ?? TERMINAL_MINIMUM_ROWS);
  const bottom = input.keyboard > 0 ? input.keyboard : input.bottomInset;
  const fits = (header: number, accessory: number) =>
    input.height - header - bottom - accessory - nativeInset >= minimumRows * input.lineHeight;
  const rungs: ReadonlyArray<Pick<TerminalChromePlan, "compactHeader" | "accessory">> = [
    { compactHeader: false, accessory: true },
    { compactHeader: true, accessory: true },
    { compactHeader: false, accessory: false },
    { compactHeader: true, accessory: false },
  ];
  for (const rung of rungs) {
    const header = rung.compactHeader ? input.headerCompact : input.headerFull;
    if (fits(header, rung.accessory ? input.accessory : 0)) {
      return { ...rung, minimumRowsFit: true };
    }
  }
  return { compactHeader: true, accessory: false, minimumRowsFit: false };
}

/**
 * The header's full and compact heights, and the paddings that produce them.
 * Compact never grows the header: it only gives back the band between the
 * controls and the status bar.
 */
export function terminalHeaderHeights(input: {
  readonly toolbar: {
    readonly height: number;
    readonly paddingTop: number;
    readonly paddingBottom: number;
  };
  readonly topInset: number;
}) {
  const compactPaddingTop = Math.min(input.toolbar.paddingTop, Math.max(input.topInset, 4));
  const compactPaddingBottom = Math.min(input.toolbar.paddingBottom, 4);
  return {
    full: input.toolbar.height + input.toolbar.paddingTop + input.toolbar.paddingBottom,
    compact: input.toolbar.height + compactPaddingTop + compactPaddingBottom,
    compactPaddingTop,
    compactPaddingBottom,
  };
}

/**
 * The pane a bent display leaves usable: the upper pane for a tabletop crease,
 * one page for a book one. Null is flat, or an unusable report, so the full
 * window stays in use. A book fold keeps the page the measured frame already
 * occupies; only a frame that spans both is pulled to the wider side.
 */
export function foldPane(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly hinge: Hinge | null;
  readonly frame?: TerminalRect | null;
}): TerminalRect | null {
  const { hinge, window } = input;
  if (hinge === null) return null;
  // A crease spans one window axis within a dp and stays short across the
  // other; anything else is a stale report or a pane, never a fold.
  const spansWidth = Math.abs(hinge.width - window.width) <= 1;
  const spansHeight = Math.abs(hinge.height - window.height) <= 1;
  if (spansWidth === spansHeight) return null;
  if (spansWidth) {
    if (hinge.y <= 0 || hinge.y >= window.height) return null;
    return { x: 0, y: 0, width: window.width, height: hinge.y };
  }
  const left = Math.max(0, hinge.x);
  const right = Math.max(0, window.width - (hinge.x + hinge.width));
  if (left === 0 && right === 0) return null;
  const leftPane = { x: 0, y: 0, width: left, height: window.height };
  const rightPane = { x: hinge.x + hinge.width, y: 0, width: right, height: window.height };
  const frame = input.frame;
  if (frame) {
    const area = (pane: TerminalRect) => {
      const clipped = clipToPane(frame, pane);
      return clipped.width * clipped.height;
    };
    // The right page wins a tie: it keeps the hinge on the reading side's edge.
    return area(rightPane) >= area(leftPane) ? rightPane : leftPane;
  }
  return right >= left ? rightPane : leftPane;
}

/** Clips a measured rect to one pane; a flat window returns it untouched. */
export function clipToPane(frame: TerminalRect, pane: TerminalRect | null): TerminalRect {
  if (pane === null) return frame;
  const x = Math.max(frame.x, pane.x);
  const y = Math.max(frame.y, pane.y);
  const right = Math.min(frame.x + frame.width, pane.x + pane.width);
  const bottom = Math.min(frame.y + frame.height, pane.y + pane.height);
  return { x, y, width: Math.max(0, right - x), height: Math.max(0, bottom - y) };
}
