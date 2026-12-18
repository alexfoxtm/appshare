import { Platform } from "react-native";

import { useNativeLayoutMetrics } from "./native-layout-metrics";

/**
 * True on an iPhone Duo, where every screen hands its controls to the system's
 * own navigation and tab bars and UIKit decides where they stand: on the
 * trailing edge in the poses that call for it, on top otherwise. The hinge
 * decides, never the idiom or the pose, so folding never swaps a screen's layout.
 */
export function useSystemBars(): boolean {
  const metrics = useNativeLayoutMetrics();
  return Platform.OS === "ios" && metrics?.hasHinge === true;
}
