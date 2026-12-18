/**
 * The Mirror screen's kept choices for this app run: Fit or Fill, the input
 * mode and whether the keyboard was up. A fold can recreate the screen while
 * the native session is handed on, so they live outside the stage and come
 * back with it. Bounded, and keyed by the press, so a new press starts fresh.
 */

import type { MirrorInputMode } from "../../../modules/appshare-mirror/src/index.ts";
import type { MirrorZoomMode } from "./mirrorZoomMode.ts";

export type MirrorScreenState = {
  /** The last settled Fit or Fill, or null before the view reported one. */
  readonly zoom: MirrorZoomMode | null;
  /** The last input mode, or null before the Mac offered one. */
  readonly input: MirrorInputMode | null;
  /** Whether the keyboard was up when the screen was last drawn. */
  readonly keyboard: boolean | null;
};

export const EMPTY_MIRROR_SCREEN_STATE: MirrorScreenState = Object.freeze({
  zoom: null,
  input: null,
  keyboard: null,
});

/** Enough for the stage, a resume and a few neighbours; never a leak. */
const MIRROR_SCREEN_STATE_LIMIT = 8;
const kept = new Map<string, MirrorScreenState>();

export function readMirrorScreenState(key: string): MirrorScreenState {
  return kept.get(key) ?? EMPTY_MIRROR_SCREEN_STATE;
}

/** Merges one field into a stage's record, making it the newest. */
export function keepMirrorScreenState(key: string, patch: Partial<MirrorScreenState>): void {
  const next = { ...readMirrorScreenState(key), ...patch };
  // Reinsert so a used record is the last to go.
  kept.delete(key);
  kept.set(key, next);
  while (kept.size > MIRROR_SCREEN_STATE_LIMIT) {
    const oldest = kept.keys().next().value;
    if (oldest === undefined) break;
    kept.delete(oldest);
  }
}
