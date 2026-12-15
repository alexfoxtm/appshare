import type { AndroidNavigationLayout } from "../../lib/androidNavigationStyle";

/**
 * Mirrors T3's floating workspace tabs (apps/mobile): the pill and its compose
 * button share one row, the pill shrinks before either drops below Android's
 * 48dp touch target, and the shadow is padding around the visible size.
 */
export const FLOATING_NAVIGATION = { edge: 16, bottom: 6, gap: 12, shadow: 8 } as const;

/** Material rail width, matching T3's native Android workspace rail. */
export const NAVIGATION_RAIL_WIDTH = 72;

/** The row starts at the left inset, so a cutout narrows the room for the pill. */
export function floatingNavigationBarWidth(windowWidth: number, leftInset: number): number {
  return windowWidth - (Math.max(leftInset, FLOATING_NAVIGATION.edge) - FLOATING_NAVIGATION.edge);
}

export interface FloatingNavigationMetrics {
  readonly height: number;
  readonly pillWidth: number;
}

export function floatingNavigationMetrics(input: {
  readonly count: number;
  readonly scale: number;
  readonly fabSize: number;
  readonly paneWidth: number;
}): FloatingNavigationMetrics {
  const unit = Math.max(1, input.scale);
  const spacing = 2 * FLOATING_NAVIGATION.edge + FLOATING_NAVIGATION.gap;
  // Share width evenly when space is tight, retaining Android's 48dp touch target.
  const height = Math.max(
    48,
    Math.min(input.fabSize, (input.paneWidth - spacing) / (input.count + 1)),
  );
  const room = input.paneWidth - (spacing + height);
  return {
    height,
    pillWidth: Math.max(0, Math.min(input.count * 72 * unit, room)),
  };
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
}): number {
  switch (input.layout) {
    case "one-ui-floating":
      return (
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
