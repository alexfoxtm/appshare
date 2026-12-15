/**
 * Merges platform creases into one `MirrorHinge`: a hinge spans one window
 * axis (within a dp) and stays short across the other, so a stale report
 * after rotation is flat until the next native one. Metrics regions are
 * judged against their own bounds; one spanning both axes is ignored.
 */

import { useMemo } from "react";
import { useWindowDimensions } from "react-native";

import type { Hinge } from "../../native/AndroidHingeObserver";
import { useNativeLayoutMetrics } from "../../native/native-layout-metrics";
import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorHinge } from "./mirrorLayout.ts";

type Crease = { readonly width: number; readonly height: number };

/**
 * Whether `crease` is a hinge band of the window: it spans exactly one window
 * axis (within a dp of rounding) and stays short across the other. A stale
 * crease from before a rotation no longer matches the window, and a rectangle
 * spanning both axes is never a crease.
 */
function isCreaseInWindow(crease: Crease, windowWidth: number, windowHeight: number): boolean {
  const spansWidth = Math.abs(crease.width - windowWidth) <= 1;
  const spansHeight = Math.abs(crease.height - windowHeight) <= 1;
  if (spansWidth === spansHeight) return false;
  return spansWidth ? crease.height < windowHeight / 2 : crease.width < windowWidth / 2;
}

function hingeFromMetrics(metrics: NativeLayoutMetrics | null): MirrorHinge | null {
  if (!metrics) return null;
  for (const region of metrics.reservedRegions) {
    if (region.kind !== "division") continue;
    // Judged against the metrics' own bounds: the native layout can be
    // narrower or shorter than the app window.
    const spansWidth = region.width >= metrics.width / 2;
    const spansHeight = region.height >= metrics.height / 2;
    // A region covering both axes is a pane, not a hinge. Ignoring it keeps
    // check order from picking an orientation for it.
    if (spansWidth === spansHeight) continue;
    return {
      orientation: spansWidth ? "horizontal" : "vertical",
      bent: null,
      rect: { x: region.x, y: region.y, width: region.width, height: region.height },
    };
  }
  return null;
}

/**
 * A reported Android crease is a bent fold by native policy, so it maps to
 * `bent: true` (never `null`) and the layout rules choose laptop or book from
 * the orientation. `null` means the native event cleared, or the report is
 * stale for this window (the stage spans it): no crease.
 */
function hingeFromAndroid(
  hinge: Hinge | null,
  windowWidth: number,
  windowHeight: number,
): MirrorHinge | null {
  if (hinge === null || !isCreaseInWindow(hinge, windowWidth, windowHeight)) return null;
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
      hingeFromAndroid(androidHinge, width, height) ??
      hingeFromMetrics(localMetrics) ??
      hingeFromMetrics(sharedMetrics),
    [androidHinge, localMetrics, sharedMetrics, width, height],
  );
}
