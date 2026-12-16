/**
 * Merges the platform crease reports into one `MirrorHinge`.
 *
 * iOS: a `division` reserved region spanning half the window or more is the
 * Duo hinge (horizontal when it spans the width, vertical when it spans the
 * height). Whether `UIHingeInteraction` carries an angle or posture is
 * UNVERIFIED against the 27.1 SDK, so iOS reports `bent: null` and the
 * laptop split follows the "Split at fold" toggle in the popover.
 *
 * Android: `MirrorStage` mounts `AndroidHingeObserver` in the stage's own
 * coordinate space and passes the view-space `Hinge` here. The native view
 * only emits while the device is bent (`HALF_OPENED` without a sensor), so a
 * reported crease is `bent: true`; an empty event clears it and the viewer
 * returns to flat. The window-space hinge is not used: the stage spans the
 * window, so stage-local and window coordinates agree, and using the
 * view-space rectangle keeps the layout in one space.
 *
 * This hook owns no observer of its own: it reads the shared metrics
 * context, the locally mounted `NativeLayoutObserver` metrics and the
 * locally mounted Android hinge passed in by `MirrorStage`, so the viewer
 * works with or without the global `NativeLayoutMetricsProvider` (which
 * stays with the integration lane). A live Android crease wins over the
 * metrics path; on Apple the Android observer is the null stub, so Apple
 * behaviour is unchanged.
 */

import { useMemo } from "react";
import { useWindowDimensions } from "react-native";

import type { Hinge } from "../../native/AndroidHingeObserver";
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

/**
 * A reported Android crease is a bent fold by native policy, so it maps to
 * `bent: true` (never `null`) and the layout rules choose laptop or book from
 * the orientation. `null` means the native event cleared: no stale crease.
 */
function hingeFromAndroid(hinge: Hinge | null): MirrorHinge | null {
  if (hinge === null) return null;
  return {
    orientation: hinge.orientation,
    bent: true,
    rect: { x: hinge.x, y: hinge.y, width: hinge.width, height: hinge.height },
  };
}

export function useMirrorPosture(
  localMetrics: NativeLayoutMetrics | null,
  androidHinge: Hinge | null = null,
): MirrorHinge | null {
  const sharedMetrics = useNativeLayoutMetrics();
  const { width, height } = useWindowDimensions();
  return useMemo(
    () =>
      hingeFromAndroid(androidHinge) ??
      hingeFromMetrics(localMetrics, width, height) ??
      hingeFromMetrics(sharedMetrics, width, height),
    [androidHinge, localMetrics, sharedMetrics, width, height],
  );
}
