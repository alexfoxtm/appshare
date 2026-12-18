import type { ReservedRegion } from "./reserved-regions";

/**
 * The page of the Duo's fold one card may occupy. The fold is a native
 * `.division` reserved region: a tall band in the book pose splits the window
 * into pages side by side, and a wide band in the laptop pose splits it into
 * one page above the other. Content placed here never crosses the crease.
 */

export interface FoldSize {
  readonly width: number;
  readonly height: number;
}

export interface FoldPage {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

export interface FoldHinge {
  readonly orientation: "horizontal" | "vertical";
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
}

function clampTo(value: number, limit: number): number {
  return Math.max(0, Math.min(limit, Number.isFinite(value) ? value : 0));
}

/**
 * The active hinge in a window, or null when nothing is folded across it (open
 * flat, the cover). A region spanning both axes is a pane, not a hinge.
 */
export function foldHinge(
  window: FoldSize,
  regions: ReadonlyArray<ReservedRegion>,
): FoldHinge | null {
  const { width, height } = window;
  if (!(width > 0) || !(height > 0)) return null;
  for (const region of regions) {
    if (region.kind !== "division") continue;
    const x = clampTo(region.x, width);
    const y = clampTo(region.y, height);
    const endX = clampTo(region.x + region.width, width);
    const endY = clampTo(region.y + region.height, height);
    if (endX <= x || endY <= y) continue;
    const spansWidth = endX - x >= width / 2;
    const spansHeight = endY - y >= height / 2;
    if (spansWidth === spansHeight) continue;
    return {
      orientation: spansHeight ? "vertical" : "horizontal",
      x,
      y,
      width: endX - x,
      height: endY - y,
    };
  }
  return null;
}

/**
 * The page a single card takes: leading in the book pose, above the fold in
 * the laptop pose. Null without an active fold. `minimumLeadingExtent` sends
 * a card to the trailing page when the leading one is too narrow to read.
 */
export function duoFoldPage(input: {
  readonly window: FoldSize;
  readonly regions: ReadonlyArray<ReservedRegion>;
  readonly minimumLeadingExtent?: number;
}): FoldPage | null {
  const hinge = foldHinge(input.window, input.regions);
  if (hinge === null) return null;
  const { width, height } = input.window;
  if (hinge.orientation === "vertical") {
    const leading = hinge.x;
    const trailing = width - (hinge.x + hinge.width);
    const minimum = input.minimumLeadingExtent ?? 0;
    return leading >= minimum || leading >= trailing
      ? { x: 0, y: 0, width: leading, height }
      : { x: hinge.x + hinge.width, y: 0, width: trailing, height };
  }
  return { x: 0, y: 0, width, height: hinge.y };
}
