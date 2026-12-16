import type { AndroidNavigationLayout } from "../../lib/androidNavigationStyle";

/**
 * Mirrors T3's floating workspace tabs (apps/mobile): the pill and its compose
 * button share one row while four 48dp targets fit, stack when they do not, and
 * the shadow is padding around the visible size.
 */
export const FLOATING_NAVIGATION = { edge: 16, bottom: 6, gap: 12, shadow: 8 } as const;

/** Material rail width, matching T3's native Android workspace rail. */
export const NAVIGATION_RAIL_WIDTH = 72;

/** Android's minimum touch target for one root destination. */
const NAVIGATION_TAB_MIN_SIZE = 48;

/** Pill padding on both sides plus its 1dp border. */
const PILL_CHROME = 2 * 4 + 2 * 1;

/** The pill never grows past its labelled height. */
const NAVIGATION_TAB_MAX_HEIGHT = 56;

/** At least 8dp between the compose button and the pill. */
const NAVIGATION_TARGET_GAP = 8;

/** One header row the floating chrome must never cover. */
const NAVIGATION_HEADER_FLOOR = 48;

/** Material's labelled destination height, its padding and the bar's border. */
const MATERIAL_NAVIGATION_ITEM_HEIGHT = 64;
const MATERIAL_NAVIGATION_ITEM_PADDING = 8;
const MATERIAL_NAVIGATION_BAR_PADDING = 8;
const MATERIAL_NAVIGATION_BORDER = 1;

/** The extended FAB's margin above the bar or the gesture area. */
export const MATERIAL_NAVIGATION_FAB_MARGIN = 16;

/**
 * Vertical room for the floating chrome above its bottom edge: the window,
 * less the system bars, the chrome's own margin and one header row. The stack
 * compacts to 48dp targets instead of climbing over the header.
 */
export function floatingNavigationMaxHeight(input: {
  readonly height: number;
  readonly topInset: number;
  readonly bottomInset: number;
}): number {
  return Math.max(
    0,
    input.height -
      input.topInset -
      input.bottomInset -
      FLOATING_NAVIGATION.bottom -
      NAVIGATION_HEADER_FLOOR,
  );
}

/**
 * The row starts at the left inset and stops at the right one, so a cutout on
 * either side narrows the room for the pill.
 */
export function floatingNavigationBarWidth(
  windowWidth: number,
  leftInset: number,
  rightInset = 0,
): number {
  return Math.max(
    0,
    windowWidth - Math.max(leftInset, FLOATING_NAVIGATION.edge) - Math.max(rightInset, 0),
  );
}

export interface FloatingNavigationMetrics {
  readonly height: number;
  readonly pillWidth: number;
  /** The compose button sits above the tabs because both cannot share one row. */
  readonly stacked: boolean;
  readonly pillPadding: number;
  /** The compose button's edge; 48 when the stack had to compact. */
  readonly composeSize: number;
  /** Space between the compose button and the pill. */
  readonly gap: number;
}

export function floatingNavigationMetrics(input: {
  readonly count: number;
  readonly scale: number;
  readonly fabSize: number;
  readonly paneWidth: number;
  /** Room from {@link floatingNavigationMaxHeight}; no bound when omitted. */
  readonly maxHeight?: number;
}): FloatingNavigationMetrics {
  const unit = Math.max(1, input.scale);
  // The button keeps its real size, so the row must budget for it, not for the
  // shorter pill height.
  const fabSize = Math.max(NAVIGATION_TAB_MIN_SIZE, input.fabSize);
  const sideBySidePillWidth = input.paneWidth - FLOATING_NAVIGATION.gap - fabSize;
  // Four 48dp targets cannot share the row with the compose button: stack them
  // and give the tabs the whole pane instead of shrinking below a touch target.
  const stacked = sideBySidePillWidth < input.count * NAVIGATION_TAB_MIN_SIZE + PILL_CHROME;
  const pillWidth = Math.max(
    0,
    Math.min(input.count * 72 * unit, stacked ? input.paneWidth : sideBySidePillWidth),
  );
  const height = Math.max(
    NAVIGATION_TAB_MIN_SIZE,
    Math.min(fabSize, stacked ? fabSize : pillWidth / Math.max(1, input.count)),
  );
  const natural: FloatingNavigationMetrics = {
    stacked,
    pillPadding: stacked ? 0 : 4,
    pillWidth,
    height,
    composeSize: fabSize,
    gap: FLOATING_NAVIGATION.gap,
  };
  if (
    input.maxHeight === undefined ||
    !stacked ||
    fabSize + FLOATING_NAVIGATION.gap + height <= input.maxHeight
  ) {
    return natural;
  }

  // The stack would reach the header: hold the 48dp floor instead. A row with
  // the floor-sized button is preferred, since it is shorter than any stack.
  const compactRowPillWidth = input.paneWidth - FLOATING_NAVIGATION.gap - NAVIGATION_TAB_MIN_SIZE;
  if (compactRowPillWidth >= input.count * NAVIGATION_TAB_MIN_SIZE + PILL_CHROME) {
    return {
      stacked: false,
      pillPadding: 4,
      pillWidth: Math.min(input.count * 72 * unit, compactRowPillWidth),
      height: Math.max(
        NAVIGATION_TAB_MIN_SIZE,
        Math.min(NAVIGATION_TAB_MAX_HEIGHT, compactRowPillWidth / Math.max(1, input.count)),
      ),
      composeSize: NAVIGATION_TAB_MIN_SIZE,
      gap: FLOATING_NAVIGATION.gap,
    };
  }
  return {
    stacked: true,
    pillPadding: 0,
    pillWidth: Math.min(input.count * 72 * unit, input.paneWidth),
    height: NAVIGATION_TAB_MIN_SIZE,
    composeSize: NAVIGATION_TAB_MIN_SIZE,
    gap: NAVIGATION_TARGET_GAP,
  };
}

/** Material's rail label: 12dp type on a 15dp line before either scale. */
export const NAVIGATION_RAIL_LABEL_LINE_HEIGHT = 15;

/**
 * The line box one rail label occupies. The style rounds the design line to sp
 * first; Android then multiplies by the font scale and density and lays the
 * line out on whole physical pixels, so the box is that ceiling back in dp.
 */
function navigationRailLabelLineHeight(input: {
  readonly scale: number;
  readonly fontScale?: number;
  readonly density?: number;
}): number {
  const density = input.density ?? 1;
  const line = Math.round(NAVIGATION_RAIL_LABEL_LINE_HEIGHT * Math.max(1, input.scale));
  return Math.ceil(line * (input.fontScale ?? 1) * density) / density;
}

/**
 * A Material rail needs room for every labelled destination above the gesture
 * area. In a short split the bottom bar keeps all four reachable instead.
 */
export function navigationRailFits(input: {
  readonly count: number;
  readonly scale: number;
  /** System font scale; 1 when the caller has no window of its own. */
  readonly fontScale?: number;
  /** Display density in physical pixels per dp; 1 without a window. */
  readonly density?: number;
  readonly height: number;
  readonly topInset: number;
  readonly bottomInset: number;
}): boolean {
  // Indicator (32), gap (3), label line and vertical padding (8).
  const itemHeight = 43 + navigationRailLabelLineHeight(input);
  const needed = input.count * itemHeight + (input.count - 1) * 12 + 32;
  return input.height - input.topInset - input.bottomInset >= needed;
}

export interface MaterialNavigationMetrics {
  /** The bar dropped its labels to keep the compose button off the header. */
  readonly compact: boolean;
  /** Rendered height of one destination. */
  readonly itemHeight: number;
  /** Space above the destinations. */
  readonly paddingTop: number;
  /** The compose button's edge; 48 when the bar had to compact. */
  readonly fabSize: number;
  /** The compose button's offset from the content's bottom edge. */
  readonly fabBottom: number;
}

/**
 * Material's bottom bar and extended FAB share one budget: the window, less
 * the system bars, the bar itself and one header row. When the labelled bar
 * would leave the FAB over the header, both drop to the 48dp floor.
 */
export function materialNavigationMetrics(input: {
  readonly height: number;
  readonly topInset: number;
  readonly bottomInset: number;
  readonly scale: number;
  readonly fabSize: number;
}): MaterialNavigationMetrics {
  const unit = Math.max(1, input.scale);
  const natural: MaterialNavigationMetrics = {
    compact: false,
    itemHeight: Math.max(
      NAVIGATION_TAB_MIN_SIZE,
      MATERIAL_NAVIGATION_ITEM_PADDING +
        Math.max(24, Math.min(28, MATERIAL_NAVIGATION_ITEM_HEIGHT - 22)) +
        3 +
        Math.round(14 * unit),
    ),
    paddingTop: MATERIAL_NAVIGATION_BAR_PADDING,
    fabSize: Math.max(NAVIGATION_TAB_MIN_SIZE, input.fabSize),
    fabBottom: MATERIAL_NAVIGATION_FAB_MARGIN,
  };
  const clearsHeader = (metrics: MaterialNavigationMetrics) =>
    input.height -
      (metrics.paddingTop + metrics.itemHeight + input.bottomInset + MATERIAL_NAVIGATION_BORDER) -
      metrics.fabBottom -
      metrics.fabSize >=
    input.topInset + NAVIGATION_HEADER_FLOOR;
  if (clearsHeader(natural)) return natural;
  // Icon-only destinations and a 48dp compose button still clear the header;
  // a window too short for even that keeps the floor instead of shrinking.
  return {
    compact: true,
    itemHeight: NAVIGATION_TAB_MIN_SIZE,
    paddingTop: 0,
    fabSize: NAVIGATION_TAB_MIN_SIZE,
    fabBottom: MATERIAL_NAVIGATION_FAB_MARGIN,
  };
}

/**
 * Bottom padding that lets the last row leave from under the floating chrome, plus the
 * gesture inset when the chrome does not consume it. No compose action, no FAB space.
 */
export function resolveNavigationContentClearance(input: {
  readonly layout: AndroidNavigationLayout;
  readonly bottomInset: number;
  readonly compose: boolean;
  readonly fabSize: number;
  readonly pillHeight: number;
  readonly stacked?: boolean;
  readonly gap?: number;
}): number {
  const fab = input.compose ? input.fabSize : 0;
  switch (input.layout) {
    case "one-ui-floating":
      return (
        (input.stacked && input.compose ? fab + (input.gap ?? FLOATING_NAVIGATION.gap) : 0) +
        input.pillHeight +
        FLOATING_NAVIGATION.bottom +
        FLOATING_NAVIGATION.shadow +
        input.bottomInset
      );
    case "material-bar":
      return fab + (input.compose ? 32 : 0);
    case "material-rail":
      return input.compose ? fab + 32 + input.bottomInset : 0;
  }
}
