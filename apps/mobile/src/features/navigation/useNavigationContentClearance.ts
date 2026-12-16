import { useRoute } from "@react-navigation/native";
import { Platform, useWindowDimensions } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import { useAndroidFloatingTabs } from "../settings/appearance/AppearancePreferencesProvider";
import {
  floatingNavigationBarWidth,
  floatingNavigationMaxHeight,
  floatingNavigationMetrics,
  materialNavigationMetrics,
  navigationRailFits,
  resolveNavigationContentClearance,
} from "./floatingNavigationMetrics";
import { canComposeOnRoute, ROOT_NAVIGATION_DESTINATIONS } from "./navigationDestinations";

/**
 * Bottom padding a scrolling root screen adds so its last row clears the
 * floating chrome. Zero on iOS, where the stack keeps its system surfaces.
 */
export function useNavigationContentClearance(): number {
  const routeName = useRoute().name;
  const floatingTabs = useAndroidFloatingTabs();
  const { width, height: windowHeight, fontScale, scale: density } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { fabSize, scale } = useAndroidControlSizing();
  if (Platform.OS !== "android") return 0;
  const preferredLayout = resolveAndroidNavigationLayout(
    width,
    floatingTabs ? "one-ui" : "material",
  );
  // Must match the surface, including the system font scale and display density:
  // a short split uses the bar instead of a clipped rail, and the reserve
  // follows that choice.
  const layout =
    preferredLayout === "material-rail" &&
    !navigationRailFits({
      count: ROOT_NAVIGATION_DESTINATIONS.length,
      scale,
      fontScale,
      density,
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
  // The Material bar compacts its own compose button; the reserve must match
  // the button the surface actually draws.
  const material = materialNavigationMetrics({
    height: windowHeight,
    topInset: insets.top,
    bottomInset: insets.bottom,
    scale,
    fabSize,
  });
  return resolveNavigationContentClearance({
    layout,
    bottomInset: insets.bottom,
    // No compose button on this route: the reserve must not keep its space.
    compose: canComposeOnRoute(routeName),
    fabSize: layout === "material-bar" ? material.fabSize : metrics.composeSize,
    pillHeight: metrics.height,
    stacked: metrics.stacked,
    gap: metrics.gap,
  });
}
