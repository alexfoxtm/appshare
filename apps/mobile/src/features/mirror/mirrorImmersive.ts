/**
 * The inset hold that keeps hiding the status bar from moving anything. Pure: no React, no
 * platform calls. Hiding the bar gives its room back to the window, and on an iPad or the Duo
 * that strip is part of the safe area, so every layout reading it would move. The hold keeps
 * the largest edges seen in the current geometry; a new geometry starts over.
 */

import type { NativeLayoutMetrics } from "../../lib/reserved-regions";
import {
  MIRROR_HINGE_CLEARANCE,
  type MirrorHinge,
  type MirrorPosture,
  type MirrorRect,
} from "./mirrorLayout.ts";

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
  /**
   * The Mirror had the status bar hidden when this geometry was first seen.
   * Kept through a geometry change: a notched iPhone keeps its top inset while
   * the bar is hidden, so the held edges alone cannot prove the bar is away.
   */
  readonly barsHidden: boolean;
};

/** The status bar and the Android navigation bar never share the bottom with the IME. */
function holdEdges(
  held: MirrorInsetEdges,
  current: MirrorInsetEdges,
  keyboardOwnsBottom: boolean,
): MirrorInsetEdges {
  return {
    top: Math.max(held.top, current.top),
    // A keyboard height is not bar room: while the IME owns the edge the
    // record keeps the bar's bottom, and the layout reads the IME's own.
    bottom: keyboardOwnsBottom ? held.bottom : Math.max(held.bottom, current.bottom),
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
    readonly barsHidden: boolean;
    /** The IME owns the bottom edge: its height is never remembered as bar room. */
    readonly keyboardOwnsBottom: boolean;
  },
): MirrorInsetHold {
  if (previous === null || previous.geometry !== input.geometry) {
    // A rotation can start from insets the hidden bar already gave up. The
    // hidden fact comes along, so the fresh hold still names the bars away.
    return {
      geometry: input.geometry,
      // A keyboard already up owns the bottom: nothing of it is kept.
      edges: { ...input.insets, bottom: input.keyboardOwnsBottom ? 0 : input.insets.bottom },
      metrics: input.metrics,
      barsHidden: input.barsHidden,
    };
  }
  const edges = holdEdges(previous.edges, input.insets, input.keyboardOwnsBottom);
  const metrics =
    input.metrics === null ||
    previous.metrics === null ||
    hasEveryEdge(input.metrics.safeArea, previous.metrics.safeArea)
      ? input.metrics
      : previous.metrics;
  const unchanged =
    edges.top === previous.edges.top &&
    edges.bottom === previous.edges.bottom &&
    edges.left === previous.edges.left &&
    edges.right === previous.edges.right &&
    metrics === previous.metrics &&
    input.barsHidden === previous.barsHidden;
  return unchanged
    ? previous
    : { geometry: input.geometry, edges, metrics, barsHidden: input.barsHidden };
}

/**
 * The layout insets: the real ones, or the held room while the bars are away.
 * While the IME owns the bottom edge its own height is the bottom, never the
 * remembered bar room.
 */
export function heldMirrorInsets(
  hold: MirrorInsetHold | null,
  current: MirrorInsetEdges,
  keyboardOwnsBottom: boolean,
): MirrorInsetEdges {
  if (hold === null) return current;
  const held = holdEdges(hold.edges, current, false);
  return keyboardOwnsBottom ? { ...held, bottom: current.bottom } : held;
}

/**
 * Whether the bars are away: the Mirror hides them, or the hold keeps room the
 * live safe area no longer has. The hidden fact is read first because a
 * notched iPhone never shrinks its top inset for the status bar. Once the bar
 * is back it reports its room again, so no edge is short of the held one.
 */
export function mirrorBarsAway(hold: MirrorInsetHold | null, current: MirrorInsetEdges): boolean {
  if (hold === null) return false;
  if (hold.barsHidden) return true;
  return (
    hold.edges.top > current.top ||
    hold.edges.left > current.left ||
    hold.edges.right > current.right
  );
}

/**
 * The picture's bottom edge while the bars are away: the glass, cleared only
 * by the IME (accepted height or reserved slot, whichever is larger) and a
 * laptop hinge. Chrome keeps the bar's room, so a revealed bar draws over the
 * picture instead of shrinking it.
 */
export function mirrorPictureBottom(input: {
  readonly windowHeight: number;
  readonly keyboardHeight: number;
  readonly keyboardReservedHeight: number;
  readonly hingeTop: number | null;
}): number {
  const keyboard = Math.max(0, input.keyboardHeight, input.keyboardReservedHeight);
  const glass = Math.max(0, input.windowHeight - keyboard);
  return input.hingeTop === null ? glass : Math.max(0, Math.min(glass, input.hingeTop));
}

/**
 * The glass Fill may reach beside a side bar: the window less the bar column. A left
 * rail keeps its right edge, a right rail its left edge. The top strip is not
 * an exclusion: it draws no background, so the picture runs under it.
 */
export function mirrorFillBounds(input: {
  readonly picture: MirrorRect;
  readonly window: { readonly width: number; readonly height: number };
  readonly rail: MirrorRect | null;
  /** An active book fold: Fill stays on the picture's own pane. */
  readonly hinge?: MirrorHinge | null;
}): MirrorRect {
  const { picture, window, rail } = input;
  const railOnLeft = rail !== null && rail.x + rail.width <= picture.x;
  const railOnRight = rail !== null && rail.x >= picture.x + picture.width;
  let left = railOnLeft ? Math.max(0, Math.min(window.width, rail.x + rail.width)) : 0;
  let right = railOnRight ? Math.max(left, Math.min(window.width, rail.x)) : window.width;
  const fold = input.hinge?.orientation === "vertical" ? input.hinge.rect : null;
  if (fold !== null && fold.x + fold.width <= picture.x) {
    left = Math.max(left, Math.min(right, fold.x + fold.width + MIRROR_HINGE_CLEARANCE));
  } else if (fold !== null && fold.x >= picture.x + picture.width) {
    right = Math.min(right, Math.max(left, fold.x - MIRROR_HINGE_CLEARANCE));
  }
  return {
    x: left,
    y: 0,
    width: Math.max(0, right - left),
    height: Math.max(0, window.height),
  };
}

/** Fill's glass extension: only Fill takes it, only while the bars are away, never past
 * the IME or a laptop hinge. `bounds` excludes chrome (the vertical side bar); without it only
 * the bottom room is taken, as on an iPhone or iPad. */
export function mirrorPictureRect(input: {
  readonly picture: MirrorRect;
  readonly windowWidth: number;
  readonly windowHeight: number;
  readonly keyboardHeight: number;
  readonly keyboardReservedHeight: number;
  readonly hinge: MirrorHinge | null;
  readonly posture: MirrorPosture;
  readonly fill: boolean;
  readonly barsAway: boolean;
  /** Duo glass, rail excluded. Absent on iPhone and iPad. */
  readonly bounds?: MirrorRect;
  /** The controls are in the horizontal strip, so no rail reserves a side. */
  readonly topStrip: boolean;
}): MirrorRect {
  if (!input.barsAway || !input.fill) return input.picture;
  const hingeTop =
    input.hinge !== null && input.hinge.orientation === "horizontal" && input.posture === "laptop"
      ? input.hinge.rect.y - MIRROR_HINGE_CLEARANCE
      : null;
  const bottom = mirrorPictureBottom({
    windowHeight: input.windowHeight,
    keyboardHeight: input.keyboardHeight,
    keyboardReservedHeight: input.keyboardReservedHeight,
    hingeTop,
  });
  if (input.bounds) {
    // The glass extension is for the picture alone. With the IME up the stage
    // is a working area, so the picture keeps the safe top and shrinks only
    // from the bottom; the reserved slot keeps that through the hide animation.
    const keyboard = Math.max(0, input.keyboardHeight, input.keyboardReservedHeight);
    const y = keyboard > 0 ? Math.max(input.bounds.y, input.picture.y) : input.bounds.y;
    const capped = Math.min(input.bounds.y + input.bounds.height, bottom);
    return { ...input.bounds, y, height: Math.max(0, capped - y) };
  }
  const height = Math.max(0, bottom - input.picture.y);
  if (!input.topStrip) return { ...input.picture, height };
  // The strip is the only chrome above the picture: nothing reserves a side
  // column, so Fill reaches the side glass under the bar's own inset.
  return {
    x: 0,
    y: input.picture.y,
    width: Math.max(0, input.windowWidth),
    height,
  };
}

/** The native metrics to lay out with: the held report while the bar is away. */
export function heldMirrorMetrics(
  hold: MirrorInsetHold | null,
  current: NativeLayoutMetrics | null,
): NativeLayoutMetrics | null {
  if (hold?.metrics == null || current == null) return current;
  return hasEveryEdge(current.safeArea, hold.metrics.safeArea) ? current : hold.metrics;
}
