/**
 * Merges the platform crease reports into one `MirrorHinge`.
 *
 * iOS: a `division` reserved region spanning half the window or more is the
 * Duo hinge (horizontal when it spans the width, vertical when it spans the
 * height). Whether `UIHingeInteraction` carries an angle or posture is
 * UNVERIFIED against the 27.1 SDK, so iOS reports `bent: null` and the
 * laptop split follows the "Split at fold" toggle in the popover.
 *
 * Android: the `T3FoldPostureView` horizontal-fold extension lands with the
 * native-controls lane; until then there is no Android hinge source in this
 * checkout and Galaxy folds read flat. The `Hinge` shape here already
 * carries `orientation`/`bent`, so that lane can feed it without touching
 * this file's callers.
 *
 * This hook owns no observer of its own: it reads the shared metrics
 * context plus the locally mounted `NativeLayoutObserver` metrics passed in
 * by `MirrorStage`, so the viewer works with or without the global
 * `NativeLayoutMetricsProvider` (which stays with the integration lane).
 */

import { useMemo } from "react";
import { useWindowDimensions } from "react-native";

import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorHinge } from "./mirrorLayout.ts";

function hingeFromMetrics(
  metrics: NativeLayoutMetrics | null,
  windowWidth: number,
  windowHeight: number,
): MirrorHinge | null {
  if (!metrics) return null;
  for (const region of metrics.reservedRegions) {
    if (region.kind !== "division") continue;
    if (region.width >= windowWidth / 2) {
      return {
        orientation: "horizontal",
        bent: null,
        rect: { x: region.x, y: region.y, width: region.width, height: region.height },
      };
    }
    if (region.height >= windowHeight / 2) {
      return {
        orientation: "vertical",
        bent: null,
        rect: { x: region.x, y: region.y, width: region.width, height: region.height },
      };
    }
  }
  return null;
}

export function useMirrorPosture(localMetrics: NativeLayoutMetrics | null): MirrorHinge | null {
  const sharedMetrics = useNativeLayoutMetrics();
  const { width, height } = useWindowDimensions();
  return useMemo(
    () =>
      hingeFromMetrics(localMetrics, width, height) ??
      hingeFromMetrics(sharedMetrics, width, height),
    [localMetrics, sharedMetrics, width, height],
  );
}
