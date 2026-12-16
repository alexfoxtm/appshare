/**
 * The inset hold that keeps hiding the status bar from moving anything.
 * Pure: no React, no platform calls.
 *
 * Hiding the status bar gives its room back to the window: on an iPad or the
 * iPhone Duo the bar's strip is part of the safe area (the iPhone's notch is
 * not the bar), so every layout reading it would move. The hold keeps the
 * largest edges seen in the current window geometry - a hide changes nothing -
 * while a new geometry (rotation, split screen, fold) starts over on the
 * values the window really has.
 */

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import type { MirrorHinge } from "./mirrorLayout.ts";

export type MirrorInsetEdges = {
  readonly top: number;
  readonly bottom: number;
  readonly left: number;
  readonly right: number;
};

/** One key for everything that makes the window a new geometry. */
export function mirrorGeometryKey(input: {
  readonly width: number;
  readonly height: number;
  readonly hinge: MirrorHinge | null;
}): string {
  const hinge = input.hinge;
  if (hinge === null) return `${input.width}x${input.height}`;
  const { x, y, width, height } = hinge.rect;
  return `${input.width}x${input.height}:${hinge.orientation}:${x},${y},${width},${height}:${hinge.bent ?? "unknown"}`;
}

/** The safe area the window had while the status bar last showed here. */
export type MirrorInsetHold = {
  readonly geometry: string;
  readonly edges: MirrorInsetEdges;
  readonly metrics: NativeLayoutMetrics | null;
};

/** The status bar never sits at the bottom: the keyboard owns that edge. */
function holdEdges(held: MirrorInsetEdges, current: MirrorInsetEdges): MirrorInsetEdges {
  return {
    top: Math.max(held.top, current.top),
    bottom: current.bottom,
    left: Math.max(held.left, current.left),
    right: Math.max(held.right, current.right),
  };
}

/** Whether a safe area still has every edge the held one had. */
function hasEveryEdge(current: MirrorInsetEdges, held: MirrorInsetEdges): boolean {
  return current.top >= held.top && current.left >= held.left && current.right >= held.right;
}

/**
 * Follows one window geometry. Edges only grow (the bar's room only leaves
 * when it hides), and the native report is kept whole only while its safe
 * area is missing an edge, so the rail's fold regions and bar limits stay the
 * ones that were drawn with the bar.
 */
export function observeInsetHold(
  previous: MirrorInsetHold | null,
  input: {
    readonly geometry: string;
    readonly insets: MirrorInsetEdges;
    readonly metrics: NativeLayoutMetrics | null;
  },
): MirrorInsetHold {
  if (previous === null || previous.geometry !== input.geometry) {
    return { geometry: input.geometry, edges: { ...input.insets }, metrics: input.metrics };
  }
  const edges = holdEdges(previous.edges, input.insets);
  const metrics =
    input.metrics === null ||
    previous.metrics === null ||
    hasEveryEdge(input.metrics.safeArea, previous.metrics.safeArea)
      ? input.metrics
      : previous.metrics;
  const unchanged =
    edges.top === previous.edges.top &&
    edges.left === previous.edges.left &&
    edges.right === previous.edges.right &&
    metrics === previous.metrics;
  return unchanged ? previous : { geometry: input.geometry, edges, metrics };
}

/** The layout insets: the real ones, or the held room while the bar is away. */
export function heldMirrorInsets(
  hold: MirrorInsetHold | null,
  current: MirrorInsetEdges,
): MirrorInsetEdges {
  return hold === null ? current : holdEdges(hold.edges, current);
}

/** The native metrics to lay out with: the held report while the bar is away. */
export function heldMirrorMetrics(
  hold: MirrorInsetHold | null,
  current: NativeLayoutMetrics | null,
): NativeLayoutMetrics | null {
  if (hold?.metrics == null || current == null) return current;
  return hasEveryEdge(current.safeArea, hold.metrics.safeArea) ? current : hold.metrics;
}
