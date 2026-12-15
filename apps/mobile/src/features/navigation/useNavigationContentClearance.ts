import { Platform, useWindowDimensions } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import { useAndroidFloatingTabs } from "../settings/appearance/AppearancePreferencesProvider";
import {
  floatingNavigationBarWidth,
  floatingNavigationMaxHeight,
  floatingNavigationMetrics,
  navigationRailFits,
  resolveNavigationContentClearance,
} from "./floatingNavigationMetrics";
import { ROOT_NAVIGATION_DESTINATIONS } from "./navigationDestinations";

/**
 * Bottom padding a scrolling root screen adds so its last row clears the
 * floating chrome. Zero on iOS, where the stack keeps its system surfaces.
 */
export function useNavigationContentClearance(): number {
  const floatingTabs = useAndroidFloatingTabs();
  const { width, height: windowHeight } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { fabSize, scale } = useAndroidControlSizing();
  if (Platform.OS !== "android") return 0;
  const preferredLayout = resolveAndroidNavigationLayout(
    width,
    floatingTabs ? "one-ui" : "material",
  );
  // Must match the surface: a short split uses the bar instead of a clipped rail.
  const layout =
    preferredLayout === "material-rail" &&
    !navigationRailFits({
      count: ROOT_NAVIGATION_DESTINATIONS.length,
      scale,
      height: windowHeight,
      topInset: insets.top,
      bottomInset: insets.bottom,
    })
      ? "material-bar"
      : preferredLayout;
  const paneWidth = floatingNavigationBarWidth(width, insets.left, insets.right);
  const metrics = floatingNavigationMetrics({
    count: ROOT_NAVIGATION_DESTINATIONS.length,
    scale,
    fabSize,
    paneWidth,
    maxHeight: floatingNavigationMaxHeight({
      height: windowHeight,
      topInset: insets.top,
      bottomInset: insets.bottom,
    }),
  });
  return resolveNavigationContentClearance({
    layout,
    bottomInset: insets.bottom,
    fabSize: metrics.composeSize,
    pillHeight: metrics.height,
    stacked: metrics.stacked,
    gap: metrics.gap,
  });
}
