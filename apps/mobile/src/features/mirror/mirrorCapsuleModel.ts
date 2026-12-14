/**
 * Pure face rules for the Mirror control capsule (round 3/3, lane A).
 *
 * The Display chip uses the name from trusted session state
 * (`describeDisplayButton` output): the app of a shared window, else the
 * display. A window title is never used here.
 *
 * One width model: the capsule's actual pane width minus the parts the row
 * really shows (Display chip, Spaces when offered, Fit when available, the
 * divider, Disconnect's lead and word), reusing the same `CAPSULE_*`
 * estimates that gate the Spaces shortcut. The Display name takes what is
 * left, capped at the R1 token cap, so the row keeps one line at normal type
 * by shortening the name first and dropping it last. At AX1 type the name
 * drops: the policy the stage used to apply with `fontScale < 1.5`.
 */

import {
  CAPSULE_DISCONNECT_CHIP,
  CAPSULE_DISCONNECT_LEAD,
  CAPSULE_DISPLAY_CHIP,
  CAPSULE_DISPLAY_NAME,
  CAPSULE_DIVIDER,
  CAPSULE_FIT_CHIP,
  CAPSULE_GAP,
  CAPSULE_INPUT_MODE_CHIP,
  CAPSULE_KEYBOARD_CHIP,
  CAPSULE_SIDE_PADDING,
  CAPSULE_ZOOM_CHIP,
  MIRROR_SPACES_SHORTCUT_WIDTH,
} from "./mirrorSpaces.ts";

export type CapsuleIdentity =
  | { readonly mode: "full"; readonly nameMaxWidth: number }
  | { readonly mode: "short"; readonly nameMaxWidth: number }
  | { readonly mode: "icon"; readonly nameMaxWidth: null };

/** `text-sm`, the chip label size. */
const CAPSULE_TEXT_SIZE = 14;

/** Average glyph advance of the UI font, as a fraction of the text size. */
const GLYPH_RATIO = 0.58;

/** px-4 on the Fit and Disconnect chips. */
const ACTION_PADDING = 16 * 2;

/** Fit text at scale 1: the chip estimate minus its padding. */
const FIT_TEXT = CAPSULE_FIT_CHIP - ACTION_PADDING;

/** Disconnect word at scale 1: the chip estimate minus its padding. */
const DISCONNECT_TEXT = CAPSULE_DISCONNECT_CHIP - ACTION_PADDING;

/**
 * AX1. Past this scale the capsule keeps its state words (Fit, Disconnect)
 * and drops the Display name instead of squeezing them.
 */
export const MIRROR_CAPSULE_LABEL_MAX_SCALE = 1.5;

/** A truncated name shorter than this says nothing useful. */
const MIN_SHORT_CHARS = 4;

function textWidth(text: string, scale: number): number {
  return text.length * CAPSULE_TEXT_SIZE * GLYPH_RATIO * scale;
}

/**
 * `capsuleIdentity({width, fontScale, name, fitAvailable, spaces})`: how much
 * of the shared name the Display chip shows in the capsule's actual width.
 *
 * - `full`: the whole name fits inside the token cap.
 * - `short`: the name is truncated to `nameMaxWidth`, the residual width.
 * - `icon`: no name; the chip keeps its symbol and chevron.
 *
 * The estimate reserves exactly the chips this row shows, so a phone with
 * Fit keeps a short name where it can and never forces Disconnect onto a
 * second row to do it.
 */
export function capsuleIdentity(input: {
  /** The capsule's own pane width: book side, tabletop deck or floating cap. */
  readonly width: number;
  readonly fontScale: number;
  readonly name: string;
  readonly fitAvailable: boolean;
  readonly spaces: boolean;
  /** The Keyboard switch is in the row (control active). */
  readonly keyboard?: boolean;
  /** The input-mode switch is in the row (full-display control active). */
  readonly inputMode?: boolean;
  /** The zoom expander replaces the direct Fit chip. */
  readonly zoomToggle?: boolean;
}): CapsuleIdentity {
  const scale = Math.max(1, input.fontScale);
  if (scale >= MIRROR_CAPSULE_LABEL_MAX_SCALE) return { mode: "icon", nameMaxWidth: null };
  const keyboard = input.keyboard === true;
  const inputMode = input.inputMode === true;
  const zoomToggle = input.zoomToggle === true;
  const fit = !zoomToggle && input.fitAvailable;
  const children =
    3 +
    (input.spaces ? 1 : 0) +
    (keyboard ? 1 : 0) +
    (inputMode ? 1 : 0) +
    (fit || zoomToggle ? 1 : 0);
  const fixed =
    CAPSULE_SIDE_PADDING +
    (children - 1) * CAPSULE_GAP +
    CAPSULE_DISPLAY_CHIP +
    (input.spaces ? MIRROR_SPACES_SHORTCUT_WIDTH : 0) +
    (keyboard ? CAPSULE_KEYBOARD_CHIP : 0) +
    (inputMode ? CAPSULE_INPUT_MODE_CHIP : 0) +
    (zoomToggle ? CAPSULE_ZOOM_CHIP : fit ? ACTION_PADDING + FIT_TEXT * scale : 0) +
    CAPSULE_DIVIDER +
    CAPSULE_DISCONNECT_LEAD +
    ACTION_PADDING +
    DISCONNECT_TEXT * scale;
  const width = Number.isFinite(input.width) ? Math.max(0, input.width) : 0;
  const available = width - fixed;
  if (available < MIN_SHORT_CHARS * CAPSULE_TEXT_SIZE * GLYPH_RATIO * scale) {
    return { mode: "icon", nameMaxWidth: null };
  }
  // The chip and the R1 proof share this cap, so neither can drift. The
  // design's `max-w-32` token is 112 at the app's 14 pt rem; 128 is the
  // proof's stated upper bound and the value the chip applies literally.
  const nameMaxWidth = Math.min(CAPSULE_DISPLAY_NAME, available);
  return textWidth(input.name, scale) <= nameMaxWidth
    ? { mode: "full", nameMaxWidth }
    : { mode: "short", nameMaxWidth };
}
