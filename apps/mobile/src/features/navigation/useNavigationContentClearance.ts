import { Platform, useWindowDimensions } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useAndroidControlSizing } from "../../components/ui/useAndroidControlSizing";
import { resolveAndroidNavigationLayout } from "../../lib/androidNavigationStyle";
import { useAndroidFloatingTabs } from "../settings/appearance/AppearancePreferencesProvider";
import {
  floatingNavigationBarWidth,
  floatingNavigationMetrics,
  resolveNavigationContentClearance,
} from "./floatingNavigationMetrics";
import { ROOT_NAVIGATION_DESTINATIONS } from "./navigationDestinations";

/**
 * Bottom padding a scrolling root screen adds so its last row clears the
 * floating chrome. Zero on iOS, where the stack keeps its system surfaces.
 */
export function useNavigationContentClearance(): number {
  const floatingTabs = useAndroidFloatingTabs();
  const { width } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { fabSize, scale } = useAndroidControlSizing();
  if (Platform.OS !== "android") return 0;
  const layout = resolveAndroidNavigationLayout(width, floatingTabs ? "one-ui" : "material");
  const paneWidth = floatingNavigationBarWidth(width, insets.left);
  const { height } = floatingNavigationMetrics({
    count: ROOT_NAVIGATION_DESTINATIONS.length,
    scale,
    fabSize,
    paneWidth,
  });
  return resolveNavigationContentClearance({
    layout,
    bottomInset: insets.bottom,
    fabSize,
    pillHeight: height,
  });
}
