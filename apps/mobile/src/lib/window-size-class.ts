/**
 * Android window size classes. The class belongs to the window, never the
 * device: folding, unfolding, split screen and rotation each produce a new
 * window and therefore a new class.
 *
 * Width: compact under 600 dp, medium from 600 to 839, expanded from 840.
 * Height: compact under 480 dp, medium from 480 to 899, expanded from 900.
 */

export type WindowSizeClass = "compact" | "medium" | "expanded";

export interface WindowSizeClasses {
  readonly width: WindowSizeClass;
  readonly height: WindowSizeClass;
}

export const ANDROID_WINDOW_WIDTH_BREAKPOINTS = { medium: 600, expanded: 840 } as const;
export const ANDROID_WINDOW_HEIGHT_BREAKPOINTS = { medium: 480, expanded: 900 } as const;

function classify(value: number, medium: number, expanded: number): WindowSizeClass {
  const size = Number.isFinite(value) ? Math.max(0, value) : 0;
  if (size < medium) return "compact";
  if (size < expanded) return "medium";
  return "expanded";
}

/** The Android width class of a window measured in dp. */
export function widthSizeClass(width: number): WindowSizeClass {
  return classify(
    width,
    ANDROID_WINDOW_WIDTH_BREAKPOINTS.medium,
    ANDROID_WINDOW_WIDTH_BREAKPOINTS.expanded,
  );
}

/** The Android height class of a window measured in dp. */
export function heightSizeClass(height: number): WindowSizeClass {
  return classify(
    height,
    ANDROID_WINDOW_HEIGHT_BREAKPOINTS.medium,
    ANDROID_WINDOW_HEIGHT_BREAKPOINTS.expanded,
  );
}

/**
 * Both classes of the current window. Callers pass live window dimensions, so
 * a fold, a split-screen resize or a rotation changes the result with no
 * device check.
 */
export function deriveWindowSizeClass(input: {
  readonly width: number;
  readonly height: number;
}): WindowSizeClasses {
  return {
    width: widthSizeClass(input.width),
    height: heightSizeClass(input.height),
  };
}
