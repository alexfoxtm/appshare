import type { Hinge } from "../../native/AndroidHingeObserver";

/** A rectangle in dp: window coordinates unless a caller says otherwise. */
export interface TerminalRect {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

/**
 * One terminal cell row. The renderer draws its grid at this same 1.35
 * line-height ratio, so a budget built on it reserves a real prompt row rather
 * than a guessed constant.
 */
export function terminalLineHeight(fontSize: number): number {
  return Math.ceil(fontSize * 1.35);
}

export interface TerminalChromePlan {
  /** The header keeps its controls but gives up its spare vertical band. */
  readonly compactHeader: boolean;
  /** The key accessory row is reserved. */
  readonly accessory: boolean;
  /** At least one prompt row still fits below the chrome. */
  readonly promptFits: boolean;
}

/**
 * Chooses what the Terminal chrome may keep in a window of this height. The
 * prompt row is the floor: the accessory goes before it, then header padding,
 * and only a window that cannot hold a row at all is reported as not fitting.
 * Rungs are tried most-useful-first so each control survives as long as it can.
 */
export function planTerminalChrome(input: {
  readonly height: number;
  readonly headerFull: number;
  readonly headerCompact: number;
  readonly keyboard: number;
  readonly bottomInset: number;
  readonly accessory: number;
  readonly lineHeight: number;
}): TerminalChromePlan {
  const bottom = input.keyboard > 0 ? input.keyboard : input.bottomInset;
  const fits = (header: number, accessory: number) =>
    input.height - header - bottom - accessory >= input.lineHeight;
  const rungs: ReadonlyArray<Pick<TerminalChromePlan, "compactHeader" | "accessory">> = [
    { compactHeader: false, accessory: true },
    { compactHeader: true, accessory: true },
    { compactHeader: false, accessory: false },
    { compactHeader: true, accessory: false },
  ];
  for (const rung of rungs) {
    const header = rung.compactHeader ? input.headerCompact : input.headerFull;
    if (fits(header, rung.accessory ? input.accessory : 0)) {
      return { ...rung, promptFits: true };
    }
  }
  return { compactHeader: true, accessory: false, promptFits: false };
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
