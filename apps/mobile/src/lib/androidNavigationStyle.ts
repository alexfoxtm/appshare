import { ANDROID_WINDOW_WIDTH_BREAKPOINTS, widthSizeClass } from "./window-size-class";

export type AndroidNavigationStyle = "one-ui" | "material";

/** Material swaps its bottom bar for a navigation rail once the window is medium width. */
export const MATERIAL_NAVIGATION_RAIL_MIN_WIDTH = ANDROID_WINDOW_WIDTH_BREAKPOINTS.medium;

export type AndroidNavigationLayout = "one-ui-floating" | "material-bar" | "material-rail";

export function resolveAndroidNavigationStyle(
  preference: AndroidNavigationStyle | undefined,
  manufacturer: string | null,
  previewEnabled: boolean,
): AndroidNavigationStyle {
  return (
    preference ??
    (manufacturer?.toLowerCase() === "samsung" || previewEnabled ? "one-ui" : "material")
  );
}

/** The One UI switch is Android-only: every other platform keeps its system tab bar. */
export function resolveAndroidFloatingTabs(
  platform: string,
  style: AndroidNavigationStyle,
): boolean {
  return platform === "android" && style === "one-ui";
}

/** One UI keeps its floating pill at every width; Material folds to a rail when wide. */
export function resolveAndroidNavigationLayout(
  width: number,
  style: AndroidNavigationStyle,
): AndroidNavigationLayout {
  if (style === "one-ui") return "one-ui-floating";
  return widthSizeClass(width) !== "compact" ? "material-rail" : "material-bar";
}
