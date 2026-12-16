/**
 * The frame-rate cap this phone asks a mirrored Mac screen for. `auto`
 * follows the display; a number caps it. The cap only reaches a screen
 * share: a window share sends no viewport (§6).
 */
export const MIRROR_FRAME_RATE_CHOICES = ["auto", 30, 60, 120] as const;

export type MirrorFrameRate = (typeof MIRROR_FRAME_RATE_CHOICES)[number];

export const DEFAULT_MIRROR_FRAME_RATE: MirrorFrameRate = "auto";

export function isMirrorFrameRate(value: unknown): value is MirrorFrameRate {
  return (MIRROR_FRAME_RATE_CHOICES as readonly unknown[]).includes(value);
}

/** A stored value, or Auto for anything invalid. */
export function normalizeMirrorFrameRate(value: unknown): MirrorFrameRate {
  return isMirrorFrameRate(value) ? value : DEFAULT_MIRROR_FRAME_RATE;
}

/** The fps cap handed to native: 0 means no cap (Auto follows the display). */
export function mirrorFrameRateCap(value: MirrorFrameRate | undefined): number {
  const rate = normalizeMirrorFrameRate(value);
  return rate === "auto" ? 0 : rate;
}

/**
 * The `maxFrameRate` view prop. Before preferences load the value is not
 * known, so it stays undefined: native then sends no Auto signal instead of
 * claiming Auto. Once known, Auto is 0 and a choice is its own rate.
 */
export function mirrorFrameRateProp(
  value: MirrorFrameRate | undefined,
  ready: boolean,
): number | undefined {
  return ready ? mirrorFrameRateCap(value) : undefined;
}

/** Maximum stream long edge in pixels. Zero leaves the resolution on Auto. */
export const MIRROR_MAX_STREAM_LONG_EDGE_CHOICES = [0, 1280, 1920, 2560, 3840] as const;

export type MirrorMaxStreamLongEdge = (typeof MIRROR_MAX_STREAM_LONG_EDGE_CHOICES)[number];

export function isMirrorMaxStreamLongEdge(value: unknown): value is MirrorMaxStreamLongEdge {
  return (MIRROR_MAX_STREAM_LONG_EDGE_CHOICES as readonly unknown[]).includes(value);
}

export function normalizeMirrorMaxStreamLongEdge(value: unknown): MirrorMaxStreamLongEdge {
  return isMirrorMaxStreamLongEdge(value) ? value : 0;
}
