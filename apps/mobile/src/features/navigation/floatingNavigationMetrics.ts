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
}

export function floatingNavigationMetrics(input: {
  readonly count: number;
  readonly scale: number;
  readonly fabSize: number;
  readonly paneWidth: number;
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
  return {
    stacked,
    pillPadding: stacked ? 0 : 4,
    pillWidth,
    height: Math.max(
      NAVIGATION_TAB_MIN_SIZE,
      Math.min(fabSize, stacked ? fabSize : pillWidth / Math.max(1, input.count)),
    ),
  };
}

/**
 * A Material rail needs room for every labelled destination above the gesture
 * area. In a short split the bottom bar keeps all four reachable instead.
 */
export function navigationRailFits(input: {
  readonly count: number;
  readonly scale: number;
  readonly height: number;
  readonly topInset: number;
  readonly bottomInset: number;
}): boolean {
  const unit = Math.max(1, input.scale);
  // Indicator (32), gap (3), label (15 * scale) and vertical padding (8).
  const itemHeight = 43 + Math.round(15 * unit);
  const needed = input.count * itemHeight + (input.count - 1) * 12 + 32;
  return input.height - input.topInset - input.bottomInset >= needed;
}

/**
 * The bottom padding scroll content needs above its own margin so the last row
 * can leave from under the floating chrome: the pill in One UI, the extended
 * FAB in Material (the bar is in flow), plus the gesture inset when the chrome
 * itself does not consume it.
 */
export function resolveNavigationContentClearance(input: {
  readonly layout: AndroidNavigationLayout;
  readonly bottomInset: number;
  readonly fabSize: number;
  readonly pillHeight: number;
  readonly stacked?: boolean;
}): number {
  switch (input.layout) {
    case "one-ui-floating":
      return (
        (input.stacked ? input.fabSize + FLOATING_NAVIGATION.gap : 0) +
        input.pillHeight +
        FLOATING_NAVIGATION.bottom +
        FLOATING_NAVIGATION.shadow +
        input.bottomInset
      );
    case "material-bar":
      return input.fabSize + 32;
    case "material-rail":
      return input.fabSize + 32 + input.bottomInset;
  }
}
